import SwiftUI

/// Раздел «Чат города» — модерация как на /admin/city-chat.php (routes/admin_chat.php).
///
/// Вкладки: «Очередь» (на проверке + с открытыми жалобами + отклонённые ИИ за 7 дней),
/// «Все» (сообщения с поиском по тексту и фильтрами статуса и города), «Муты», «Журнал».
/// Комнаты, объявления от «Города» и настройки чата — на сайте.
///
/// Ручки: GET /api/admin/city-chat/stats; GET …/queue?page → {items, total, page, pages};
/// GET …/messages?status&city_id&q&page; POST …/messages/{id}/decide {action: publish|hide|delete, reason?};
/// POST …/rooms/{room_id}/pin {message_id}; POST …/users/{id}/mute {hours: 1|24|168|0, reason?};
/// POST …/users/{id}/unmute; GET …/mutes → {items}; GET …/log?page&message_id.
///
/// `openId` — сообщение из push chat_report: если оно на первой странице очереди, карточка
/// открывается сразу. `subtab` — "queue" | "messages" | "mutes" | "log".
struct CityChatModRootView: View {
    let openId: Int?

    @StateObject private var queue = PagedListModel(path: "/api/admin/city-chat/queue", searchParam: nil)
    @StateObject private var messages = PagedListModel(path: "/api/admin/city-chat/messages", searchParam: "q")
    @StateObject private var mutes = PagedListModel(path: "/api/admin/city-chat/mutes", searchParam: nil)
    @StateObject private var log = PagedListModel(path: "/api/admin/city-chat/log", searchParam: nil)
    @StateObject private var stats = ObjectLoader(path: "/api/admin/city-chat/stats")
    @State private var tab: CityChatModTab
    @State private var selected: JSON?
    @State private var detailShown = false
    @State private var deepLinkPending: Bool
    @State private var deepLinkMissed = false

    init(openId: Int? = nil, subtab: String? = nil) {
        self.openId = openId
        let start = CityChatModTab(rawValue: subtab ?? "") ?? .queue
        _tab = State(initialValue: start)
        _deepLinkPending = State(initialValue: openId != nil && start == .queue)
    }

    var body: some View {
        content
            .safeAreaInset(edge: .top) { tabPicker }
            .navigationTitle(AdminSection.cityChat.title)
            .navigationBarTitleDisplayMode(.inline)
            .task { await stats.loadIfNeeded() }
            .onChange(of: queue.state) { s in queueStateChanged(s) }
            .onChange(of: tab) { _ in
                deepLinkMissed = false
                Task { await stats.load() }
            }
            .navigationDestination(isPresented: $detailShown) { detail }
    }

    @ViewBuilder
    private var content: some View {
        switch tab {
        case .queue:
            AdminListScreen(AdminSection.cityChat.title, model: queue, searchPrompt: nil,
                            emptyText: "Очередь пуста",
                            header: AnyView(queueHeader),
                            row: { item in rowButton(item) })
        case .messages:
            AdminListScreen(AdminSection.cityChat.title, model: messages, searchPrompt: "Текст сообщения",
                            filters: messageFilters, emptyText: "Сообщений нет",
                            row: { item in rowButton(item) })
        case .mutes:
            CityChatModMutesScreen(model: mutes, onChanged: { userChanged() })
        case .log:
            CityChatModLogScreen(model: log)
        }
    }

    private var tabPicker: some View {
        Picker("Вкладка", selection: $tab) {
            ForEach(CityChatModTab.allCases) { t in
                Text(tabTitle(t)).tag(t)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Brand.bg)
    }

    private func tabTitle(_ t: CityChatModTab) -> String {
        let n: Int
        switch t {
        case .queue: n = stats.data["queue"].intValue
        case .mutes: n = stats.data["mutes"].intValue
        default: n = 0
        }
        return n > 0 ? t.title + " (" + String(n) + ")" : t.title
    }

    private var queueHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            CityChatModStatsHeader(stats: stats)
            if deepLinkMissed {
                CityModMissedBanner(text: missedText, onClose: { deepLinkMissed = false })
            }
        }
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
    }

    private var missedText: String {
        let n = openId.map { "#" + String($0) } ?? ""
        return "Сообщение \(n) из уведомления не нашлось в очереди — возможно, его уже разобрали. Проверьте «Журнал»."
    }

    /// Фильтры вкладки «Все»: статус и город (список городов — из сводки).
    private var messageFilters: [ListFilter] {
        var out = [CityChatModFormat.statusFilter]
        let cities = stats.data["cities"].array.compactMap { c -> PickerOption? in
            guard let id = c["id"].int, let name = c["name"].nonEmptyString else { return nil }
            return PickerOption(value: String(id), label: name)
        }
        if !cities.isEmpty {
            out.append(ListFilter(key: "city_id", title: "Город", options: cities, allLabel: "Все города"))
        }
        return out
    }

    private func rowButton(_ item: JSON) -> some View {
        Button {
            open(item)
        } label: {
            CityChatModRow(item: item)
        }
        .accessibilityHint("Открыть карточку")
    }

    @ViewBuilder
    private var detail: some View {
        if let item = selected {
            CityChatModDetailView(item: item,
                                  onChanged: { row in applyChange(row) },
                                  onUserChanged: { userChanged() })
                .id(item.stableID)
        } else {
            EmptyView()
        }
    }

    // MARK: - Действия

    private func open(_ item: JSON) {
        selected = item
        detailShown = true
    }

    /// Первая загрузка очереди после push: сообщение есть — открыть, нет — подсказка.
    private func queueStateChanged(_ s: LoadState) {
        guard deepLinkPending, let id = openId else { return }
        switch s {
        case .loaded, .empty:
            deepLinkPending = false
            if let found = queue.items.first(where: { $0.id == id }) {
                open(found)
            } else {
                deepLinkMissed = true
            }
        case .failed:
            deepLinkPending = false
        default:
            break
        }
    }

    /// Решение в карточке: из очереди сообщение уходит (сервер закрыл жалобы, оно больше не «на проверке»),
    /// во «Все» — обновляется (или уходит, если не подходит под фильтр статуса).
    private func applyChange(_ row: JSON) {
        guard let id = row.id else { return }
        let st = row["status"].stringValue
        if st == "pending" { queue.replace(row) } else { queue.remove(id: id) }
        if let f = messages.filter("status"), f != st {
            messages.remove(id: id)
        } else {
            messages.replace(row)
        }
        Task { await stats.load() }
    }

    /// Мут или снятие мута: пометка «автор в муте» меняется во всех его сообщениях.
    private func userChanged() {
        Task {
            if queue.state != .idle { await queue.refresh() }
            if messages.state != .idle { await messages.refresh() }
            if mutes.state != .idle { await mutes.refresh() }
            await stats.load()
        }
    }
}

/// Вкладки раздела «Чат города».
enum CityChatModTab: String, CaseIterable, Identifiable {
    case queue, messages, mutes, log

    var id: String { rawValue }

    var title: String {
        switch self {
        case .queue: return "Очередь"
        case .messages: return "Все"
        case .mutes: return "Муты"
        case .log: return "Журнал"
        }
    }
}

/// Готовые причины, сроки и фильтры чата.
enum CityChatModFormat {
    static let statusFilter = ListFilter(key: "status", title: "Статус", options: [
        PickerOption(value: "published", label: "Опубликовано"),
        PickerOption(value: "pending", label: "На проверке"),
        PickerOption(value: "rejected", label: "Отклонено ИИ"),
        PickerOption(value: "hidden", label: "Скрыто"),
        PickerOption(value: "deleted", label: "Удалено"),
    ], allLabel: "Все статусы")

    /// Частые причины скрытия и мута (пишутся в журнал чата).
    static let reasons = ["Оскорбления", "Мат", "Спам", "Мошенничество", "Личные данные", "Повторные нарушения правил"]
}

/// Сводка чата: очередь, сегодня, онлайн, муты; выключен ли чат и есть ли ИИ-проверка.
struct CityChatModStatsHeader: View {
    @ObservedObject var stats: ObjectLoader

    var body: some View {
        switch stats.state {
        case .failed(let msg):
            ErrorBanner(message: msg, retry: { Task { await stats.load() } })
        case .loaded:
            loaded
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var loaded: some View {
        let d = stats.data
        if d["enabled"].bool == false {
            InfoBanner("Чат выключен — жители его не видят. Включается на сайте: «Настройки» → блок «Чат».",
                       systemImage: "pause.circle", color: Brand.amber)
        }
        if d["ai"].bool == false {
            Text("ИИ-проверка не настроена: сообщения публикуются сразу, сюда попадают только жалобы.")
                .font(.caption)
                .foregroundColor(Brand.muted)
        }
        tiles(d)
    }

    private func tiles(_ d: JSON) -> some View {
        let cols = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
        let week: String = "за неделю " + Fmt.number(d["week"])
        let authors: String = "авторов за неделю " + Fmt.number(d["authors_week"])
        let ai: String = "отклонено ИИ за неделю " + Fmt.number(d["ai_rejected_week"])
        return LazyVGrid(columns: cols, spacing: 8) {
            AdsStatTile(label: "В очереди", value: Fmt.number(d["queue"]), extra: ai)
            AdsStatTile(label: "Сегодня", value: Fmt.number(d["today"]), extra: week)
            AdsStatTile(label: "Сейчас в чате", value: Fmt.number(d["online"]), extra: authors)
            AdsStatTile(label: "Мутов", value: Fmt.number(d["mutes"]), extra: "действуют сейчас")
        }
    }
}

/// Строка сообщения: статус, ИИ, жалобы, автор, комната и город, текст.
struct CityChatModRow: View {
    let item: JSON

    private var status: String? { item["status"].string }
    private var verdict: String? { item["ai_verdict"].string }

    private var placeLine: String {
        var parts: [String] = []
        if let r = item["room_title"].nonEmptyString { parts.append(r) }
        if let c = item["city_name"].nonEmptyString { parts.append(c) }
        parts.append(Fmt.date(item["created_at"]))
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                StatusBadge(CityModFormat.statusLabel(status, chat: true), color: CityModFormat.statusColor(status))
                if let ai = CityModFormat.aiLabel(verdict) {
                    StatusBadge(ai, color: CityModFormat.aiColor(verdict))
                }
                if item["reports_count"].intValue > 0 {
                    StatusBadge("жалоб: " + item["reports_count"].stringValue, color: Brand.red)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundColor(Brand.muted)
                    .accessibilityHidden(true)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(item["author"]["name"].nonEmptyString ?? "—")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if item["author"]["muted_until"].nonEmptyString != nil {
                    Text("в муте")
                        .font(.caption)
                        .foregroundColor(Brand.redText)
                }
            }
            Text(placeLine)
                .font(.caption)
                .foregroundColor(Brand.muted)
                .lineLimit(1)
            Text(item["text"].nonEmptyString ?? "(без текста)")
                .font(.subheadline)
                .lineLimit(4)
        }
        .foregroundColor(Brand.text)
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// Вкладка «Муты»: у кого сейчас запрет писать в чат, «Снять мут».
struct CityChatModMutesScreen: View {
    @ObservedObject var model: PagedListModel
    let onChanged: () -> Void

    var body: some View {
        AdminListScreen(AdminSection.cityChat.title, model: model, searchPrompt: nil,
                        emptyText: "Мутов нет",
                        row: { item in CityChatModMuteRow(item: item, onUnmute: { try await unmute(item) }) })
    }

    private func unmute(_ item: JSON) async throws {
        let uid = item["user_id"].intValue
        guard uid > 0 else { return }
        try await API.shared.post("/api/admin/city-chat/users/" + String(uid) + "/unmute")
        // У строк мута нет поля id — список перечитываем целиком.
        await model.refresh()
        onChanged()
    }
}

/// Строка мута.
struct CityChatModMuteRow: View {
    let item: JSON
    let onUnmute: () async throws -> Void

    private var term: String {
        CityModFormat.untilText(item["until"].string, forever: item["forever"].boolValue)
    }

    private var byLine: String {
        let who = item["admin_name"].nonEmptyString ?? "автомут"
        return who + ", " + Fmt.date(item["created_at"])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(item["name"].nonEmptyString ?? "Без имени")
                    .font(.subheadline.weight(.semibold))
                Text("#" + item["user_id"].stringValue)
                    .font(.caption)
                    .foregroundColor(Brand.muted)
                Spacer(minLength: 6)
                Text(term)
                    .font(.caption)
                    .foregroundColor(Brand.redText)
            }
            if let r = item["reason"].nonEmptyString {
                Text(r)
                    .font(.subheadline)
            }
            Text(byLine)
                .font(.caption)
                .foregroundColor(Brand.muted)
            ActionButton("Снять мут", systemImage: "speaker.wave.2", style: .plain,
                         confirm: ConfirmAction(title: "Снять мут?", message: "Человек снова сможет писать в чат города.",
                                                confirmLabel: "Снять")) {
                try await onUnmute()
            }
            .font(.subheadline)
        }
        .padding(.vertical, 2)
    }
}

/// Вкладка «Журнал» чата (и журнал одного сообщения — `CityChatModMessageLogView`).
struct CityChatModLogScreen: View {
    @ObservedObject var model: PagedListModel
    var title: String = AdminSection.cityChat.title

    var body: some View {
        AdminListScreen(title, model: model, searchPrompt: nil,
                        emptyText: "Ничего не найдено",
                        row: { item in CityChatModLogRow(item: item) })
    }
}

/// Журнал действий по одному сообщению (GET /api/admin/city-chat/log?message_id=).
struct CityChatModMessageLogView: View {
    @StateObject private var model: PagedListModel

    init(messageId: Int) {
        _model = StateObject(wrappedValue: PagedListModel(path: "/api/admin/city-chat/log", searchParam: nil,
                                                          baseQuery: ["message_id": String(messageId)]))
    }

    var body: some View {
        CityChatModLogScreen(model: model, title: "История сообщения")
    }
}

/// Строка журнала чата.
struct CityChatModLogRow: View {
    let item: JSON

    private var who: String {
        item["admin_name"].nonEmptyString ?? CityModFormat.actor(item["actor"].string)
    }

    private var target: String {
        var parts: [String] = [who]
        if let m = item["message_id"].int { parts.append("сообщение #" + String(m)) }
        if let u = item["user_name"].nonEmptyString { parts.append(u) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(CityModFormat.chatAction(item["action"].string))
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 6)
                Text(Fmt.date(item["created_at"]))
                    .font(.caption)
                    .foregroundColor(Brand.muted)
            }
            Text(target)
                .font(.caption)
                .foregroundColor(Brand.muted)
            if let r = item["reason"].nonEmptyString {
                Text(r)
                    .font(.subheadline)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
