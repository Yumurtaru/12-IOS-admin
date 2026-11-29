import SwiftUI
import Combine

/// Постраничный загрузчик списка с поиском и фильтрами.
///
/// Понимает все формы ответов админки:
///   * `{items:[…], total, page, pages}` (большинство /api/admin/*),
///   * `{items:[…], total, page, per, pages, counts}` (регистрации),
///   * `{items:[…]}` без страниц (user-topups), объект с `has_more`,
///   * страницы в `meta` (`meta.total/pages/page`), * простой массив `[…]`.
/// Элементы ищутся в `itemsKey`, а если он не задан — в data (массив) либо
/// в data.items / data.rows / data.list / data.data.
///
/// ```
/// @StateObject private var model = PagedListModel(path: "/api/admin/shops")
/// // фильтр «Статус»: model.setFilter("status", "active")  (nil — «Все»)
/// // поиск: model.searchText = "пекарня" (уходит как q, с задержкой 0,4 с)
/// ```
/// Поздние ответы старых запросов (сменили фильтр, пока грузилось) отбрасываются.
@MainActor
final class PagedListModel: ObservableObject {
    /// Загруженные строки (всех страниц), без дублей по id.
    @Published private(set) var items: [JSON] = []
    /// Состояние первой страницы.
    @Published private(set) var state: LoadState = .idle
    /// Идёт догрузка следующей страницы.
    @Published private(set) var isLoadingMore = false
    /// Ошибка догрузки (список при этом остаётся).
    @Published private(set) var loadMoreError: String?
    /// Ошибка обновления при уже показанном списке.
    @Published private(set) var refreshError: String?
    /// Всего записей по данным сервера (nil — сервер не сообщил).
    @Published private(set) var total: Int?
    /// Есть ли ещё страницы.
    @Published private(set) var hasMore = false
    /// Поле data ответа ПЕРВОЙ страницы целиком — для counts, stats, total_paid и т.п.
    @Published private(set) var lastData: JSON = .null
    /// Поле meta ответа первой страницы.
    @Published private(set) var lastMeta: JSON = .null
    /// Значения фильтров: имя параметра запроса → значение. Менять через setFilter.
    @Published private(set) var filters: [String: String] = [:]
    /// Текст поиска (уходит параметром `searchParam` с задержкой).
    @Published var searchText: String = "" {
        didSet { if searchText != oldValue { scheduleSearch() } }
    }

    /// Путь списка, например "/api/admin/shops".
    let path: String
    /// Ключ массива внутри data (nil — автоопределение).
    let itemsKey: String?
    /// Имя параметра поиска (nil — поиска нет).
    let searchParam: String?
    /// Имя параметра страницы.
    let pageParam: String
    /// Постоянные параметры запроса (не фильтры).
    var baseQuery: [String: String]
    /// Параметр и значение размера страницы, если ручка его принимает (["per": "50"]).
    let perPage: (param: String, value: Int)?

    private var page = 1
    private var generation = 0
    /// Идёт загрузка первой страницы — loadMore в это время не стартует.
    private var firstPageInFlight = false
    /// Аудит 2026-11: строк, убранных `remove(id:)` после загрузки (одобрили / отклонили в очереди,
    /// удалили): сервер сдвинул следующие страницы на столько же, и страница page+1 пропустила бы
    /// их. `loadMore` отступает на нужное число страниц назад (дубли отсеет appendUnique).
    private var removedSinceLoad = 0
    /// Строк на первой странице — размер страницы, если ручка не принимает `perPage`.
    private var firstPageCount = 0
    private var searchTask: Task<Void, Never>?
    /// Волна 74 (AD-1): текст поиска (без пробелов по краям), с которым ушла последняя загрузка первой страницы.
    private var lastSentSearch = ""
    /// А19-1: правки строк (убрали / заменили), сделанные, пока шла загрузка. Ответ, ушедший ДО правки (поиск, «потянуть вниз»,
    /// догрузка), несёт старые строки — без этого убранная (одобренная, удалённая) строка возвращалась в список, а заменённая
    /// откатывалась к прежнему виду. Накладываем правки на пришедший ответ; очищаются при старте и конце каждой загрузки.
    private var removedDuringLoad = Set<String>()
    private var replacedDuringLoad: [String: JSON] = [:]

    private var loadInFlight: Bool { firstPageInFlight || isLoadingMore }
    /// Волна 37: возврат из долгого фона — тихо перечитать список (строки остаются до ответа).
    private var returnObserver: AnyCancellable?

    private func observeReturn() {
        returnObserver = NotificationCenter.default.publisher(for: .adminReturnedAfterLongAway)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in await self?.refreshAfterLongAway() }
            }
    }

    private func refreshAfterLongAway() async {
        guard !loadInFlight else { return }
        // Прокрутили дальше первой страницы — не схлопываем список и позицию (обновит жест «потянуть»).
        guard page <= 1 else { return }
        switch state {
        case .loaded, .empty: await refresh()
        default: break
        }
    }

    /// Волна 35: задан ли поиск или один из снимаемых фильтров (пустой список — «ничего не нашлось»).
    func hasActiveQuery(clearable keys: [String]) -> Bool {
        if !searchText.trimmingCharacters(in: .whitespaces).isEmpty { return true }
        return keys.contains { filters[$0] != nil }
    }

    /// Сбросить поиск и снимаемые фильтры одной перезагрузкой.
    func resetQuery(clearing keys: [String]) {
        for k in keys { filters[k] = nil }
        if !searchText.isEmpty { searchText = "" }
        searchTask?.cancel()
        items = []
        Task { await reload() }
    }

    private func resetLoadEdits() {
        removedDuringLoad = []
        replacedDuringLoad = [:]
    }

    /// Строки ответа с учётом правок, сделанных за время запроса.
    private func applyLoadEdits(_ list: [JSON]) -> [JSON] {
        if removedDuringLoad.isEmpty && replacedDuringLoad.isEmpty { return list }
        return list.filter { !removedDuringLoad.contains($0.stableID) }.map { replacedDuringLoad[$0.stableID] ?? $0 }
    }

    /// - Parameters:
    ///   - path: путь GET-списка;
    ///   - itemsKey: где лежит массив в data (nil — автоматически);
    ///   - searchParam: имя параметра поиска ("q"), nil — без поиска;
    ///   - pageParam: имя параметра страницы ("page");
    ///   - baseQuery: постоянные параметры;
    ///   - filters: начальные значения фильтров;
    ///   - perPage: размер страницы, если ручка его принимает.
    init(path: String, itemsKey: String? = nil, searchParam: String? = "q", pageParam: String = "page",
         baseQuery: [String: String] = [:], filters: [String: String] = [:],
         perPage: (param: String, value: Int)? = nil) {
        self.path = path
        self.itemsKey = itemsKey
        self.searchParam = searchParam
        self.pageParam = pageParam
        self.baseQuery = baseQuery
        self.filters = filters
        self.perPage = perPage
        observeReturn()
    }

    // MARK: - Управление

    /// Загрузить первую страницу, если ещё не загружали.
    func loadIfNeeded() async {
        if state == .idle { await reload() }
    }

    /// Загрузить заново с первой страницы (спиннер, если строк ещё нет).
    func reload() async {
        await loadFirstPage(showSpinner: items.isEmpty)
    }

    /// Обновить «потянув вниз»: строки остаются на экране до ответа.
    func refresh() async {
        await loadFirstPage(showSpinner: false)
    }

    /// Установить фильтр (nil или "" — снять) и перезагрузить.
    func setFilter(_ key: String, _ value: String?) {
        let v = value ?? ""
        if v.isEmpty { filters[key] = nil } else { filters[key] = v }
        items = []
        Task { await reload() }
    }

    /// Значение фильтра или nil.
    func filter(_ key: String) -> String? { filters[key] }

    /// Догрузить, если показана последняя строка.
    func loadMoreIfNeeded(current item: JSON) async {
        guard let last = items.last, last.stableID == item.stableID else { return }
        await loadMore()
    }

    /// Догрузить следующую страницу.
    func loadMore() async {
        // Пока грузится первая страница (поиск/потянуть вниз), старый номер page + новое поколение
        // пропускали страницы 2…N — подгрузку не начинаем.
        guard hasMore, !isLoadingMore, !firstPageInFlight, state == .loaded else { return }
        isLoadingMore = true
        loadMoreError = nil
        resetLoadEdits()
        let gen = generation
        if removedSinceLoad > 0 {
            // Убранные строки сдвинули страницы сервера — отступить на столько страниц, сколько они заняли.
            let per = max(1, perPage?.value ?? firstPageCount)
            page = max(0, page - (removedSinceLoad + per - 1) / per)
            removedSinceLoad = 0
        }
        var rounds = 0
        while true {
            let nextPage = page + 1
            do {
                let res = try await API.shared.getResult(path, query: query(page: nextPage))
                guard gen == generation else { return }
                let before = items.count
                let rawItems = extractItems(res.data)
                appendUnique(applyLoadEdits(rawItems))
                page = nextPage
                updatePaging(data: res.data, meta: res.meta, received: rawItems.count)
                rounds += 1
                // Страница целиком из уже показанных (сдвиг: сверху появились новые строки) — список не вырос,
                // последняя строка та же, и подгрузка по её появлению больше не сработала бы. Берём следующую.
                if items.count == before && hasMore && rounds < 3 { continue }
            } catch {
                if gen == generation && !APIError.isCancellation(error) {
                    loadMoreError = APIError.describe(error)
                }
            }
            break
        }
        if gen == generation { isLoadingMore = false; resetLoadEdits() }
    }

    /// Заменить строку с тем же id (после действия над объектом).
    func replace(_ item: JSON) {
        if loadInFlight { replacedDuringLoad[item.stableID] = item }
        guard let idx = items.firstIndex(where: { $0.stableID == item.stableID }) else { return }
        items[idx] = item
    }

    /// Убрать строку по id (удалили / ушла из фильтра).
    func remove(id: Int) {
        let key = String(id)
        if loadInFlight { removedDuringLoad.insert(key); replacedDuringLoad[key] = nil }
        let before = items.count
        items.removeAll { $0.stableID == key }
        if items.count < before { removedSinceLoad += before - items.count }
        // Счётчик уменьшаем, только если строка действительно убрана (id мог уже не быть в списке).
        if items.count < before, let t = total { total = max(0, t - 1) }
        if items.isEmpty && state == .loaded { state = .empty(nil) }
    }

    /// Изменить строку по id на месте: `model.update(id: 5) { $0 = newJSON }`.
    func update(id: Int, _ change: (inout JSON) -> Void) {
        let key = String(id)
        guard let idx = items.firstIndex(where: { $0.stableID == key }) else { return }
        var row = items[idx]
        change(&row)
        items[idx] = row
        if loadInFlight { replacedDuringLoad[key] = row }
    }

    // MARK: - Внутреннее

    private func query(page p: Int) -> [String: String?] {
        var q: [String: String?] = [:]
        for (k, v) in baseQuery { q[k] = v }
        for (k, v) in filters { q[k] = v }
        if let sp = searchParam {
            let t = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { q[sp] = t }
        }
        q[pageParam] = String(p)
        if let pp = perPage { q[pp.param] = String(pp.value) }
        return q
    }

    private func loadFirstPage(showSpinner: Bool) async {
        generation += 1
        let gen = generation
        lastSentSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        // Флаг держит только последняя загрузка первой страницы (более ранняя устарела по gen).
        firstPageInFlight = true
        resetLoadEdits()
        defer { if gen == generation { firstPageInFlight = false; resetLoadEdits() } }
        if showSpinner { state = .loading }
        isLoadingMore = false
        loadMoreError = nil
        do {
            let res = try await API.shared.getResult(path, query: query(page: 1))
            guard gen == generation else { return }
            let raw = extractItems(res.data)
            let list = applyLoadEdits(raw)
            items = []
            appendUnique(list)
            page = 1
            removedSinceLoad = 0
            firstPageCount = list.count
            lastData = res.data
            lastMeta = res.meta
            refreshError = nil
            updatePaging(data: res.data, meta: res.meta, received: raw.count)
            // Убранные за время запроса строки сервер в «всего» ещё считал.
            if raw.count != list.count, let t = total { total = max(0, t - (raw.count - list.count)) }
            state = items.isEmpty ? .empty(nil) : .loaded
        } catch {
            guard gen == generation else { return }
            if APIError.isCancellation(error) {
                // task экрана отменён: вернуть .idle, иначе loadIfNeeded не перезагрузит и спиннер вечный.
                if state == .loading { state = .idle }
                return
            }
            let msg = APIError.describe(error)
            if items.isEmpty {
                state = .failed(msg)
            } else {
                refreshError = msg
                state = .loaded
            }
        }
    }

    private func extractItems(_ data: JSON) -> [JSON] {
        if let k = itemsKey { return data[k].array }
        if data.isArray { return data.array }
        for k in ["items", "rows", "list", "data"] where data[k].isArray {
            return data[k].array
        }
        return []
    }

    private func appendUnique(_ list: [JSON]) {
        var seen = Set(items.map { $0.stableID })
        for row in list where !seen.contains(row.stableID) {
            seen.insert(row.stableID)
            items.append(row)
        }
    }

    private func updatePaging(data: JSON, meta: JSON, received: Int) {
        let src = data.isObject ? data : .null
        let t = src["total"].int ?? meta["total"].int
        total = t
        let pages = src["pages"].int ?? meta["pages"].int ?? meta["last_page"].int
        if received == 0 {
            hasMore = false
        } else if let pages = pages {
            hasMore = page < pages
        } else if let more = src["has_more"].bool ?? meta["has_more"].bool {
            hasMore = more
        } else if let t = t {
            hasMore = items.count < t
        } else {
            hasMore = false
        }
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            if Task.isCancelled { return }
            // Волна 74 (AD-1): добавили/убрали только пробел по краям — запрос тот же, лишнего запроса и мигания нет.
            if let s = self, s.searchText.trimmingCharacters(in: .whitespacesAndNewlines) == s.lastSentSearch,
               s.state == .loaded || s.state == .empty(nil) { return }
            await self?.reload()
        }
    }
}

/// Фильтр-меню для AdminListScreen: параметр запроса и варианты значений.
///
/// ```
/// ListFilter(key: "status", title: "Статус", options: [
///     PickerOption(value: "active", label: "Активные"),
///     PickerOption(value: "blocked", label: "Заблокированные"),
/// ])
/// ```
struct ListFilter: Identifiable {
    /// Имя параметра запроса.
    let key: String
    /// Подпись чипа, когда ничего не выбрано.
    let title: String
    /// Варианты.
    let options: [PickerOption]
    /// Подпись варианта «без фильтра» (nil — варианта нет, выбор обязателен).
    var allLabel: String? = "Все"

    var id: String { key }

    /// - Parameters:
    ///   - key: параметр запроса;
    ///   - title: подпись чипа;
    ///   - options: варианты;
    ///   - allLabel: подпись «без фильтра» (nil — нельзя снять).
    init(key: String, title: String, options: [PickerOption], allLabel: String? = "Все") {
        self.key = key
        self.title = title
        self.options = options
        self.allLabel = allLabel
    }
}

/// Вариант выбора: значение для сервера и подпись для человека.
struct PickerOption: Hashable, Identifiable {
    /// Значение (уходит на сервер).
    let value: String
    /// Подпись.
    let label: String

    var id: String { value }

    init(value: String, label: String) {
        self.value = value
        self.label = label
    }
}
