import SwiftUI

/// Раздел «Посещения» (счётчик П-106): отчёт по площадке и по заведению.
///
/// Ручки (только администратор площадки, конверт {ok,data}):
///   GET /api/v1/admin/visits        — отчёт (`period`, `group`, `shop_id?`); те же блоки, что у продавца,
///                                     плюс `top_shops`, `by_city`, `live_now`;
///   GET /api/v1/admin/visits/shops  — заведения со счётчиками (выбор заведения);
///   GET /api/admin/visits/export    — выгрузка Excel (`format=xlsx`).
/// Разбор толерантный: нет поля — блок скрыт или «—»; проценты — число или строка, целое может прийти как 87.
/// Старый сервер (404) — понятный текст «Обновите сайт», приложение не падает.

/// Выбранное заведение.
struct VisitsShopRef: Identifiable, Hashable {
    let id: Int
    let name: String
}

/// Строка блока с полосой.
struct VisitsRow: Identifiable {
    let id: Int
    let title: String
    let value: Int
    let extra: String?
}

/// Форматирование и разбор полей отчёта.
enum VisitsFmt {
    /// Число с одним знаком после запятой без хвостового «,0».
    static func trimmed(_ d: Double) -> String {
        let r = (d * 10).rounded() / 10
        if abs(r) < 1e9 && r == r.rounded() { return String(Int(r)) }
        return String(format: "%.1f", r).replacingOccurrences(of: ".", with: ",")
    }

    /// «31,5 %»; null — nil.
    static func pct(_ j: JSON) -> String? {
        guard let d = j.double else { return nil }
        return trimmed(d) + "\u{00A0}%"
    }

    /// «+12 %» / «−5,5 %» / «0 %»; null (в прошлом периоде 0) — nil.
    static func change(_ j: JSON) -> String? {
        guard let d = j.double else { return nil }
        if d > 0 { return "+" + trimmed(d) + "\u{00A0}%" }
        if d < 0 { return "−" + trimmed(abs(d)) + "\u{00A0}%" }
        return "0\u{00A0}%"
    }

    static func changeColor(_ j: JSON) -> Color {
        guard let d = j.double else { return Brand.muted }
        if d > 0 { return Brand.greenText }
        if d < 0 { return Brand.redText }
        return Brand.muted
    }

    /// «42 с» / «2 мин 5 с»; нет данных — «—».
    static func duration(_ j: JSON) -> String {
        guard let dv = j.double, dv.isFinite, dv >= 0, dv < 1e7 else { return "—" }
        let s = Int(dv.rounded())
        if s < 60 { return String(s) + "\u{00A0}с" }
        let m = s / 60
        let rest = s % 60
        return String(m) + "\u{00A0}мин " + String(rest) + "\u{00A0}с"
    }

    static func hourLabelText(_ h: Int) -> String { h == 0 ? "0" : String(h) }

    /// Дробное число («2,4»); нет данных — «—».
    static func decimal1(_ j: JSON) -> String {
        guard let d = j.double else { return "—" }
        return trimmed(d)
    }

    static func platformTitle(_ p: String) -> String {
        switch p {
        case "ios": return "iPhone"
        case "android": return "Android"
        case "web_mobile": return "Сайт с телефона"
        case "web_desktop": return "Сайт с компьютера"
        case "": return "—"
        default: return p
        }
    }

    static func sourceTitle(_ s: String) -> String {
        switch s {
        case "home": return "Главная"
        case "search": return "Поиск"
        case "menu": return "Меню"
        case "map": return "Карта"
        case "feed": return "Лента"
        case "push": return "Push-уведомление"
        case "link": return "Ссылка"
        case "promo": return "Акция"
        case "qr": return "QR-код"
        case "other": return "Другое"
        case "": return "Не указан"
        default: return s
        }
    }

    static func dow(_ n: Int) -> String {
        let names = ["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс"]
        if n >= 1 && n <= 7 { return names[n - 1] }
        return ""
    }

    /// Разреженную тепловую карту (только ячейки с просмотрами) — в сетку 7×24 с нулями.
    static func heatGrid(_ j: JSON) -> [[Int]] {
        var grid: [[Int]] = Array(repeating: Array(repeating: 0, count: 24), count: 7)
        for r in j.array {
            let d = r["dow"].intValue
            let h = r["hour"].intValue
            if d < 1 || d > 7 || h < 0 || h > 23 { continue }
            grid[d - 1][h] += r["views"].intValue
        }
        return grid
    }

    /// 24 значения по часам (нет часа — 0), порядок не важен.
    static func hours(_ j: JSON) -> [Int] {
        var out: [Int] = Array(repeating: 0, count: 24)
        for r in j.array {
            let h = r["hour"].intValue
            if h < 0 || h > 23 { continue }
            out[h] += r["views"].intValue
        }
        return out
    }

    /// Подпись периода из ответа: «1 дек — 30 дек».
    static func periodText(_ p: JSON) -> String? {
        guard let a = p["from"].nonEmptyString, let b = p["to"].nonEmptyString else { return nil }
        if a == b { return Fmt.day(a) }
        return Fmt.day(a) + " — " + Fmt.day(b)
    }

    /// Текст ошибки; 404 — сервер без раздела.
    static func errorText(_ error: Error) -> String {
        if let e = error as? APIError, e.status == 404 {
            return "Обновите сайт: на сервере ещё нет раздела «Посещения»."
        }
        return APIError.describe(error)
    }

    static let periods: [PickerOption] = [
        PickerOption(value: "today", label: "Сегодня"),
        PickerOption(value: "yesterday", label: "Вчера"),
        PickerOption(value: "7days", label: "7 дней"),
        PickerOption(value: "30days", label: "30 дней"),
        PickerOption(value: "month", label: "Этот месяц"),
        PickerOption(value: "prev_month", label: "Прошлый месяц"),
        PickerOption(value: "quarter", label: "Квартал"),
        PickerOption(value: "year", label: "Год"),
    ]

    /// Группировка по умолчанию для периода: длинные периоды — недели/месяцы.
    static func defaultGroup(for period: String) -> String {
        switch period {
        case "quarter": return "week"
        case "year": return "month"
        default: return "day"
        }
    }

    static let groups: [PickerOption] = [
        PickerOption(value: "day", label: "По дням"),
        PickerOption(value: "week", label: "По неделям"),
        PickerOption(value: "month", label: "По месяцам"),
    ]
}

/// Загрузка отчёта. Ответ прежнего запроса, пришедший позже нового, отбрасывается (generation).
@MainActor
final class VisitsModel: ObservableObject {
    @Published var period: String = "30days"
    @Published var group: String = "day"
    @Published var shop: VisitsShopRef?
    @Published private(set) var state: LoadState = .idle
    @Published private(set) var data: JSON = .null
    @Published private(set) var refreshing = false
    @Published private(set) var refreshError: String?

    private var generation = 0
    private var runs = 0

    func query() -> [String: String?] {
        var q: [String: String?] = ["period": period]
        q["group"] = group
        if let s = shop { q["shop_id"] = String(s.id) }
        return q
    }

    func exportQuery() -> [String: String?] {
        var q = query()
        q["format"] = "xlsx"
        return q
    }

    func loadIfNeeded() async {
        if state == .idle { await load(reset: false) }
    }

    /// `reset` — сменилось заведение: старые цифры чужого заведения не показываем.
    func load(reset: Bool) async {
        generation += 1
        let gen = generation
        runs += 1
        if reset || data.isNull {
            data = .null
            state = .loading
        }
        refreshing = true
        refreshError = nil
        do {
            let d = try await API.shared.get("/api/v1/admin/visits", query: query())
            guard gen == generation else { finishRun(); return }
            data = d
            state = .loaded
        } catch {
            guard gen == generation else { finishRun(); return }
            if APIError.isCancellation(error) {
                if state == .loading { state = .idle }
                finishRun()
                return
            }
            let text = VisitsFmt.errorText(error)
            if data.isNull {
                state = .failed(text)
            } else {
                state = .loaded
                refreshError = text
            }
        }
        finishRun()
    }

    private func finishRun() {
        runs -= 1
        if runs <= 0 {
            runs = 0
            refreshing = false
        }
    }
}

/// Строка заведения в выборе.
struct VisitsShopRow: Identifiable {
    let id: Int
    let name: String
    let city: String
    let views: Int
    let uniques: Int
    let orders: Int
    let conversion: String?

    static func parse(_ j: JSON) -> VisitsShopRow? {
        guard let id = j["shop_id"].int else { return nil }
        return VisitsShopRow(id: id, name: j["name"].nonEmptyString ?? ("Заведение " + String(id)),
                             city: j["city"].stringValue, views: j["views"].intValue,
                             uniques: j["uniques"].intValue, orders: j["orders"].intValue,
                             conversion: VisitsFmt.pct(j["conversion_pct"]))
    }
}

/// Список заведений со счётчиками (GET /api/v1/admin/visits/shops): поиск, сортировка, постраничная подгрузка.
@MainActor
final class VisitsShopsModel: ObservableObject {
    @Published private(set) var items: [VisitsShopRow] = []
    @Published private(set) var state: LoadState = .idle
    @Published private(set) var loadingMore = false
    @Published private(set) var moreError: String?
    @Published var sort: String = "views"
    @Published var query: String = ""

    var period: String = "30days"
    private var page = 1
    private var pages = 1
    private var generation = 0

    private func params(page p: Int) -> [String: String?] {
        var q: [String: String?] = [
            "period": period, "sort": sort, "dir": sort == "name" ? "asc" : "desc",
            "page": String(p), "per_page": "30",
        ]
        let t = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { q["q"] = t }
        return q
    }

    func reload() async {
        generation += 1
        let gen = generation
        if items.isEmpty { state = .loading }
        do {
            let d = try await API.shared.get("/api/v1/admin/visits/shops", query: params(page: 1))
            guard gen == generation else { return }
            var rows: [VisitsShopRow] = []
            for j in d["items"].array {
                if let r = VisitsShopRow.parse(j) { rows.append(r) }
            }
            items = rows
            page = 1
            pages = Swift.max(1, d["pages"].intValue)
            moreError = nil
            state = rows.isEmpty ? .empty("Заведений не найдено") : .loaded
        } catch {
            guard gen == generation else { return }
            if APIError.isCancellation(error) {
                if state == .loading { state = .idle }
                return
            }
            if items.isEmpty {
                state = .failed(VisitsFmt.errorText(error))
            } else {
                moreError = VisitsFmt.errorText(error)
            }
        }
    }

    func loadMoreIfNeeded(current: VisitsShopRow) async {
        guard let last = items.last, last.id == current.id else { return }
        guard !loadingMore, page < pages, state == .loaded else { return }
        loadingMore = true
        moreError = nil
        let gen = generation
        defer { loadingMore = false }
        do {
            let d = try await API.shared.get("/api/v1/admin/visits/shops", query: params(page: page + 1))
            guard gen == generation else { return }
            var known = Set(items.map { $0.id })
            for j in d["items"].array {
                if let r = VisitsShopRow.parse(j), !known.contains(r.id) {
                    known.insert(r.id)
                    items.append(r)
                }
            }
            page += 1
            pages = Swift.max(page, d["pages"].intValue)
        } catch {
            guard gen == generation else { return }
            if !APIError.isCancellation(error) { moreError = VisitsFmt.errorText(error) }
        }
    }
}
