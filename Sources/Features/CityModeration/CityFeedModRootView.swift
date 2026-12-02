import SwiftUI

/// Раздел «Лента «Мой город»» — модерация как на /admin/city-feed.php (routes/admin_feed.php).
///
/// Вкладки: «На проверке» (pending), «Жалобы» (есть открытые жалобы), «Опубликовано»,
/// «Отклонено» (rejected + hidden), «Баны», «Журнал». В очереди — переключатель
/// «Посты / Комментарии».
///
/// Ручки: GET /api/admin/feed/stats; GET /api/admin/feed/queue?tab&kind&page → {items, total, page, pages};
/// POST /api/admin/feed/{posts|comments}/{id}/decide {action: publish|reject|hide|delete, reason?}
/// (reject — причина обязательна, её получит автор); POST /api/admin/feed/posts/{id}/pin {pinned};
/// POST /api/admin/feed/users/{id}/ban {days: 1|7|30|0, reason?}; POST …/unban;
/// GET /api/admin/feed/bans → {items}; GET /api/admin/feed/log?page.
///
/// `openId` — пост или комментарий из push feed_report: если он на первой странице вкладки,
/// карточка открывается сразу. `subtab` — вкладка ("reports"), с «:comment» — комментарии.
struct CityFeedModRootView: View {
    let openId: Int?

    @StateObject private var queue: PagedListModel
    @StateObject private var bans = PagedListModel(path: "/api/admin/feed/bans", searchParam: nil)
    @StateObject private var log = PagedListModel(path: "/api/admin/feed/log", searchParam: nil)
    @StateObject private var stats = ObjectLoader(path: "/api/admin/feed/stats")
    @State private var tab: CityFeedModTab
    @State private var kind: CityFeedModKind
    @State private var selected: JSON?
    @State private var detailShown = false
    @State private var deepLinkPending: Bool
    @State private var deepLinkMissed = false

    init(openId: Int? = nil, subtab: String? = nil) {
        self.openId = openId
        let start = CityFeedModTab.parse(subtab)
        let queueTab: CityFeedModTab = start.tab.isQueue ? start.tab : .review
        _tab = State(initialValue: start.tab)
        _kind = State(initialValue: start.kind)
        _deepLinkPending = State(initialValue: openId != nil && start.tab.isQueue)
        _queue = StateObject(wrappedValue: PagedListModel(path: "/api/admin/feed/queue", searchParam: nil,
                                                          filters: ["tab": queueTab.rawValue, "kind": start.kind.rawValue]))
    }

    var body: some View {
        content
            .safeAreaInset(edge: .top) { tabBar }
            .navigationTitle(AdminSection.cityFeed.title)
            .navigationBarTitleDisplayMode(.inline)
            .task { await stats.loadIfNeeded() }
            .onChange(of: queue.state) { s in queueStateChanged(s) }
            .onChange(of: tab) { t in tabChanged(t) }
            .onChange(of: kind) { k in kindChanged(k) }
            .navigationDestination(isPresented: $detailShown) { detail }
    }

    @ViewBuilder
    private var content: some View {
        switch tab {
        case .bans:
            CityFeedModBansScreen(model: bans, onChanged: { userChanged() })
        case .log:
            CityFeedModLogScreen(model: log)
        default:
            queueScreen
        }
    }

    private var queueScreen: some View {
        AdminListScreen(AdminSection.cityFeed.title, model: queue, searchPrompt: nil,
                        emptyText: tab.emptyText,
                        header: AnyView(queueHeader),
                        row: { item in rowButton(item) })
    }

    private var queueHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            CityFeedModStateBanner(stats: stats)
            Picker("Что показать", selection: $kind) {
                ForEach(CityFeedModKind.allCases) { k in
                    Text(k.title).tag(k)
                }
            }
            .pickerStyle(.segmented)
            if deepLinkMissed {
                CityModMissedBanner(text: missedText, onClose: { deepLinkMissed = false })
            }
        }
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
    }

    private var missedText: String {
        let n = openId.map { "#" + String($0) } ?? ""
        return "Запись \(n) из уведомления не нашлась на первой странице — возможно, её уже разобрали. Проверьте «Журнал»."
    }

    private var tabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(CityFeedModTab.allCases) { t in
                    CityModChip(title: chipTitle(t), selected: tab == t) { tab = t }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(Brand.bg)
    }

    private func chipTitle(_ t: CityFeedModTab) -> String {
        let n: Int
        switch t {
        case .review: n = stats.data["review"].intValue
        case .reports: n = stats.data["reports"].intValue
        case .bans: n = stats.data["bans"].intValue
        default: n = 0
        }
        return n > 0 ? t.title + " (" + String(n) + ")" : t.title
    }

    private func rowButton(_ item: JSON) -> some View {
        Button {
            open(item)
        } label: {
            CityFeedModRow(item: item)
        }
        .accessibilityHint("Открыть карточку")
    }

    @ViewBuilder
    private var detail: some View {
        if let item = selected {
            CityFeedModDetailView(item: item,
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

    private func tabChanged(_ t: CityFeedModTab) {
        deepLinkMissed = false
        if t.isQueue && queue.filter("tab") != t.rawValue {
            queue.setFilter("tab", t.rawValue)
        }
        Task { await stats.load() }
    }

    private func kindChanged(_ k: CityFeedModKind) {
        deepLinkMissed = false
        queue.setFilter("kind", k.rawValue)
    }

    /// Первая загрузка очереди после push: запись есть на странице — открыть, нет — подсказка.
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

    /// Решение в карточке: строка уходит из вкладки (одобрили из «На проверке») или обновляется.
    private func applyChange(_ row: JSON) {
        guard let id = row.id else { return }
        if tab.isQueue && !tab.keeps(row) {
            queue.remove(id: id)
        } else {
            queue.replace(row)
        }
        Task { await stats.load() }
    }

    /// Бан или снятие бана: пометка «автор забанен» меняется во всех строках автора.
    private func userChanged() {
        Task {
            if queue.state != .idle { await queue.refresh() }
            if bans.state != .idle { await bans.refresh() }
            await stats.load()
        }
    }
}

/// Вкладки раздела «Лента «Мой город»». rawValue вкладок очереди — параметр tab ручки queue.
enum CityFeedModTab: String, CaseIterable, Identifiable {
    case review, reports, published, rejected, bans, log

    var id: String { rawValue }

    var title: String {
        switch self {
        case .review: return "На проверке"
        case .reports: return "Жалобы"
        case .published: return "Опубликовано"
        case .rejected: return "Отклонено"
        case .bans: return "Баны"
        case .log: return "Журнал"
        }
    }

    /// Вкладка — очередь /api/admin/feed/queue (не баны и не журнал).
    var isQueue: Bool { self != .bans && self != .log }

    var emptyText: String {
        switch self {
        case .review: return "Ничего не ждёт проверки"
        case .reports: return "Открытых жалоб нет"
        case .published: return "Опубликованного нет"
        case .rejected: return "Отклонённого и скрытого нет"
        default: return "Пусто"
        }
    }

    /// Останется ли строка в этой вкладке после решения (условия как в routes/admin_feed.php).
    func keeps(_ row: JSON) -> Bool {
        let st = row["status"].stringValue
        switch self {
        case .review: return st == "pending"
        case .reports: return st != "deleted" && CityModFormat.openReports(row) > 0
        case .published: return st == "published"
        case .rejected: return st == "rejected" || st == "hidden"
        default: return true
        }
    }

    /// "reports" → «Жалобы», посты; "reports:comment" → «Жалобы», комментарии; nil/чужое → «На проверке».
    static func parse(_ subtab: String?) -> (tab: CityFeedModTab, kind: CityFeedModKind) {
        let parts = (subtab ?? "").split(separator: ":").map { String($0) }
        let tab = parts.first.flatMap { CityFeedModTab(rawValue: $0) } ?? .review
        let kind: CityFeedModKind = parts.count > 1 && parts[1] == "comment" ? .comment : .post
        return (tab, kind)
    }
}

/// Посты или комментарии (параметр kind ручки queue).
enum CityFeedModKind: String, CaseIterable, Identifiable {
    case post, comment

    var id: String { rawValue }

    var title: String {
        switch self {
        case .post: return "Посты"
        case .comment: return "Комментарии"
        }
    }
}

/// Готовые причины и подписи ленты.
enum CityFeedModFormat {
    /// Причины отказа (CityFeed::AI_REASONS на сервере + общая). Её увидит автор.
    static let rejectReasons = [
        "Нарушение правил ленты",
        "Оскорбления недопустимы",
        "Нецензурные выражения недопустимы",
        "Ссылки, реклама сайтов и мессенджеров запрещены",
        "Похоже на мошенничество",
        "Запрещённое содержание",
        "Нельзя публиковать личные данные других людей",
        "Спам и массовая реклама",
    ]

    /// Частые причины бана (для журнала модераторов).
    static let banReasons = ["Спам", "Оскорбления", "Мошенничество", "Повторные нарушения правил"]

    /// Статус после действия, если сервер его не прислал.
    static func statusAfter(_ action: String) -> String {
        switch action {
        case "publish": return "published"
        case "reject": return "rejected"
        case "hide": return "hidden"
        case "delete": return "deleted"
        default: return ""
        }
    }
}

/// Состояние раздела: выключен, режим модерации. Ошибка сводки — плашкой.
struct CityFeedModStateBanner: View {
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
            InfoBanner("Лента выключена — жители её не видят. Включается на сайте: «Лента «Мой город»» → «Настройки».",
                       systemImage: "pause.circle", color: Brand.amber)
        }
        Text(modeText(d["moderation"].string))
            .font(.caption)
            .foregroundColor(Brand.muted)
    }

    private func modeText(_ mode: String?) -> String {
        mode == "manual"
            ? "Режим: ручная премодерация — посты и комментарии ждут решения здесь."
            : "Режим: проверяет ИИ, сомнительное и отклонённое попадает сюда."
    }
}

/// Строка очереди: статус, вердикт ИИ, жалобы, автор, текст.
struct CityFeedModRow: View {
    let item: JSON

    private var status: String? { item["status"].string }
    private var verdict: String? { item["ai_verdict"].string }

    private var authorLine: String {
        let a = item["author"]
        let name = a["name"].nonEmptyString ?? "—"
        return a["type"].string == "shop" ? name + " · заведение" : name
    }

    /// Тема, закреплён, бан автора, фото — одной строкой.
    private var extraLine: String? {
        var parts: [String] = []
        if let t = item["topic_label"].nonEmptyString { parts.append(t) }
        if item["pinned"].boolValue { parts.append("закреплён") }
        if item["author_ban"].nonEmptyString != nil { parts.append("автор забанен") }
        let photos = item["photos"].array.count
        if photos > 0 { parts.append("фото: " + String(photos)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                StatusBadge(CityModFormat.statusLabel(status, chat: false), color: CityModFormat.statusColor(status))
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
            HStack(alignment: .firstTextBaseline) {
                Text(authorLine)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(Fmt.date(item["created_at"]))
                    .font(.caption)
                    .foregroundColor(Brand.muted)
            }
            if let ctx = item["post_text"].nonEmptyString {
                Text("К посту: " + ctx)
                    .font(.caption)
                    .foregroundColor(Brand.muted)
                    .lineLimit(2)
            }
            Text(item["text"].nonEmptyString ?? "(без текста)")
                .font(.subheadline)
                .lineLimit(4)
            if let extra = extraLine {
                Text(extra)
                    .font(.caption)
                    .foregroundColor(Brand.muted)
            }
        }
        .foregroundColor(Brand.text)
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// Вкладка «Баны»: у кого сейчас бан в ленте, «Снять бан».
struct CityFeedModBansScreen: View {
    @ObservedObject var model: PagedListModel
    let onChanged: () -> Void

    var body: some View {
        AdminListScreen(AdminSection.cityFeed.title, model: model, searchPrompt: nil,
                        emptyText: "Банов нет",
                        row: { item in CityFeedModBanRow(item: item, onUnban: { try await unban(item) }) })
    }

    private func unban(_ item: JSON) async throws {
        let uid = item["user_id"].intValue
        guard uid > 0 else { return }
        try await API.shared.post("/api/admin/feed/users/" + String(uid) + "/unban")
        // У строк бана нет поля id — список перечитываем целиком.
        await model.refresh()
        onChanged()
    }
}

/// Строка бана.
struct CityFeedModBanRow: View {
    let item: JSON
    let onUnban: () async throws -> Void

    private var term: String {
        CityModFormat.untilText(item["until"].string, forever: item["forever"].boolValue)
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
            if let p = item["phone"].nonEmptyString {
                Text(Fmt.phone(p))
                    .font(.caption)
                    .foregroundColor(Brand.muted)
            }
            if let r = item["reason"].nonEmptyString {
                Text(r)
                    .font(.subheadline)
            }
            ActionButton("Снять бан", systemImage: "hand.thumbsup", style: .plain,
                         confirm: ConfirmAction(title: "Снять бан?", message: "Человек снова сможет публиковать в ленте.",
                                                confirmLabel: "Снять")) {
                try await onUnban()
            }
            .font(.subheadline)
        }
        .padding(.vertical, 2)
    }
}

/// Вкладка «Журнал»: решения модераторов, ИИ и автоскрытие по жалобам.
struct CityFeedModLogScreen: View {
    @ObservedObject var model: PagedListModel

    var body: some View {
        AdminListScreen(AdminSection.cityFeed.title, model: model, searchPrompt: nil,
                        emptyText: "Действий пока не было",
                        row: { item in CityFeedModLogRow(item: item) })
    }
}

/// Строка журнала ленты.
struct CityFeedModLogRow: View {
    let item: JSON

    private var who: String {
        item["admin_name"].nonEmptyString ?? CityModFormat.actor(item["actor"].string)
    }

    private var target: String {
        let t: String
        switch item["target_type"].stringValue {
        case "post": t = "пост"
        case "comment": t = "комментарий"
        default: t = "человек"
        }
        return t + " #" + item["target_id"].stringValue
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(CityModFormat.feedAction(item["action"].string))
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 6)
                Text(Fmt.date(item["created_at"]))
                    .font(.caption)
                    .foregroundColor(Brand.muted)
            }
            Text(who + " · " + target)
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
