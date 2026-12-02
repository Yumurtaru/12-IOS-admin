import SwiftUI

/// Карточка поста или комментария ленты «Мой город»: текст, фото, опрос, жалобы,
/// решение модератора и бан автора. Кнопки — как на сайте (admin-city-feed.js):
///  * «Опубликовать» / «Вернуть в ленту» — не опубликованное и не удалённое;
///  * «Отклонить с причиной…» — причина обязательна, её получит автор;
///  * «Скрыть из ленты» — опубликованное (с подтверждением);
///  * «Закрепить» / «Открепить» — опубликованный пост;
///  * «Удалить» — с подтверждением: вернуть нельзя, фото поста стираются (CityFeed::decide);
///  * «Запретить публиковать…» на 1, 7, 30 дней или навсегда; «Снять бан».
/// Любое решение закрывает все жалобы на этот объект (так делает сервер).
struct CityFeedModDetailView: View {
    let onChanged: (JSON) -> Void
    let onUserChanged: () -> Void

    @State private var item: JSON
    @State private var rejectShown = false
    @State private var banChoice: CityFeedModBanChoice?
    @State private var photo: CityFeedModPhoto?

    init(item: JSON, onChanged: @escaping (JSON) -> Void, onUserChanged: @escaping () -> Void) {
        self.onChanged = onChanged
        self.onUserChanged = onUserChanged
        _item = State(initialValue: item)
    }

    private var status: String { item["status"].stringValue }
    private var isComment: Bool { item["kind"].string == "comment" }
    private var kindPath: String { isComment ? "comments" : "posts" }
    private var author: JSON { item["author"] }
    private var authorId: Int { author["user_id"].intValue }
    private var pinned: Bool { item["pinned"].boolValue }
    private var verdict: String? { item["ai_verdict"].string }

    private var title: String {
        let n = "#" + item["id"].stringValue
        return isComment ? "Комментарий " + n : "Пост " + n
    }

    var body: some View {
        List {
            headerSection
            textSection
            if !item["photos"].array.isEmpty {
                photosSection
            }
            if item["poll"].isArray {
                pollSection
            }
            if !item["reports"].array.isEmpty {
                reportsSection
            }
            actionsSection
            authorSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $rejectShown) { rejectSheet }
        .sheet(item: $banChoice) { c in banSheet(c) }
        .sheet(item: $photo) { p in CityFeedModPhotoSheet(path: p.path) }
    }

    // MARK: - Секции

    private var headerSection: some View {
        Section {
            HStack(spacing: 6) {
                StatusBadge(CityModFormat.statusLabel(status, chat: false), color: CityModFormat.statusColor(status))
                if let ai = CityModFormat.aiLabel(verdict) {
                    StatusBadge(ai, color: CityModFormat.aiColor(verdict))
                }
                if pinned {
                    StatusBadge("Закреплён", color: Brand.green)
                }
                Spacer(minLength: 0)
            }
            KVRow("Когда", Fmt.date(item["created_at"]))
            if let t = item["topic_label"].nonEmptyString {
                KVRow("Тема", t)
            }
            if !isComment && item["likes_count"].exists {
                KVRow("Лайков · комментариев", item["likes_count"].stringValue + " · " + item["comments_count"].stringValue)
            }
            if item["needs_manual"].boolValue {
                Text("ИИ просит ручной проверки.")
                    .font(.subheadline)
                    .foregroundColor(Brand.amberText)
            }
            if let r = item["ai_reason"].nonEmptyString {
                Text("Подсказка ИИ: " + r)
                    .font(.subheadline)
                    .foregroundColor(Brand.muted)
            }
            if let r = item["reject_reason"].nonEmptyString {
                Text("Причина отказа: " + r)
                    .font(.subheadline)
                    .foregroundColor(Brand.redText)
            }
        }
    }

    private var textSection: some View {
        Section {
            if isComment, let ctx = item["post_text"].nonEmptyString {
                Text("К посту #" + item["post_id"].stringValue + ": " + ctx)
                    .font(.footnote)
                    .foregroundColor(Brand.muted)
            }
            Text(item["text"].nonEmptyString ?? "(без текста)")
                .font(.body)
                .textSelection(.enabled)
        } header: {
            Text("Текст")
        }
    }

    private var photosSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(item["photos"].array, id: \.stableID) { p in
                        Button {
                            photo = CityFeedModPhoto(path: p["full"].nonEmptyString ?? p["thumb"].stringValue)
                        } label: {
                            AsyncImageView(path: p["thumb"].string, size: 96, cornerRadius: 10)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Фото, открыть крупно")
                    }
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("Фото")
        }
    }

    private var pollSection: some View {
        Section {
            ForEach(Array(item["poll"].array.enumerated()), id: \.offset) { pair in
                HStack {
                    Text(pair.element["text"].stringValue)
                    Spacer(minLength: 8)
                    Text(Fmt.number(pair.element["votes"]))
                        .monospacedDigit()
                        .foregroundColor(Brand.muted)
                }
                .font(.subheadline)
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text("Опрос")
        }
    }

    private var reportsSection: some View {
        Section {
            ForEach(Array(item["reports"].array.enumerated()), id: \.offset) { pair in
                CityModReportLine(report: pair.element)
            }
        } header: {
            Text("Жалобы")
        }
    }

    private var actionsSection: some View {
        Section {
            if status != "published" && status != "deleted" {
                ActionButton(status == "pending" ? "Опубликовать" : "Вернуть в ленту", systemImage: "checkmark.circle",
                             style: .plain, confirm: publishConfirm) {
                    try await decide("publish", reason: nil)
                }
            }
            if status != "rejected" && status != "deleted" {
                Button {
                    rejectShown = true
                } label: {
                    Label("Отклонить с причиной…", systemImage: "xmark.circle")
                }
            }
            if status == "published" {
                ActionButton("Скрыть из ленты", systemImage: "eye.slash", style: .plain, confirm: hideConfirm) {
                    try await decide("hide", reason: nil)
                }
            }
            if !isComment && status == "published" {
                ActionButton(pinned ? "Открепить" : "Закрепить вверху ленты", systemImage: pinned ? "pin.slash" : "pin",
                             style: .plain) {
                    try await setPinned(!pinned)
                }
            }
            if status != "deleted" {
                ActionButton("Удалить", systemImage: "trash", role: .destructive, style: .plain, confirm: deleteConfirm) {
                    try await decide("delete", reason: nil)
                }
            } else {
                Text("Удалено — вернуть нельзя.")
                    .foregroundColor(Brand.muted)
            }
        } header: {
            Text("Решение")
        } footer: {
            Text("Любое решение закрывает все жалобы на эту запись.")
        }
    }

    private var authorSection: some View {
        Section {
            KVRow("Имя", author["name"].nonEmptyString)
            if author["type"].string == "shop" {
                KVRow("Кто", "Заведение")
            }
            if let p = author["phone"].nonEmptyString {
                KVRow("Телефон", Fmt.phone(p))
            }
            if let b = item["author_ban"].nonEmptyString {
                Text(b)
                    .font(.subheadline)
                    .foregroundColor(Brand.redText)
            }
            if authorId > 0 {
                Menu {
                    ForEach(CityFeedModBanChoice.all) { c in
                        Button(c.title) { banChoice = c }
                    }
                } label: {
                    Label("Запретить публиковать…", systemImage: "hand.raised")
                }
                if item["author_ban"].nonEmptyString != nil {
                    ActionButton("Снять бан", systemImage: "hand.thumbsup", style: .plain,
                                 confirm: ConfirmAction(title: "Снять бан?", message: "Автор снова сможет публиковать в ленте.",
                                                        confirmLabel: "Снять")) {
                        try await unban()
                    }
                }
            }
        } header: {
            Text("Автор")
        } footer: {
            if author["type"].string == "shop" {
                Text("Пост от имени заведения: бан получит сотрудник, который его опубликовал.")
            } else if authorId == 0 {
                Text("Официальный пост площадки — бан не применяется.")
            }
        }
    }

    // MARK: - Подтверждения и листы

    private var publishConfirm: ConfirmAction? {
        guard status != "pending" else { return nil }
        return ConfirmAction(title: "Вернуть в ленту?", message: "Запись снова увидят все жители города.",
                             confirmLabel: "Вернуть")
    }

    private var hideConfirm: ConfirmAction {
        ConfirmAction(title: "Скрыть из ленты?", message: "Запись пропадёт из ленты. Вернуть можно кнопкой «Вернуть в ленту».",
                      confirmLabel: "Скрыть", destructive: true)
    }

    private var deleteConfirm: ConfirmAction {
        let what = isComment ? "Комментарий" : "Пост и его фото"
        return ConfirmAction(title: "Удалить навсегда?", message: what + " удалятся без возможности вернуть.",
                             confirmLabel: "Удалить", destructive: true)
    }

    private var rejectSheet: some View {
        ModerationReasonSheet(title: "Отклонить", message: "Запись не появится в ленте, автор получит уведомление с причиной.",
                              reasons: CityFeedModFormat.rejectReasons, placeholder: "Причина (увидит автор)",
                              submitTitle: "Отклонить", allowEmpty: false) { reason in
            try await decide("reject", reason: reason)
        }
    }

    private func banSheet(_ c: CityFeedModBanChoice) -> some View {
        let who = author["name"].nonEmptyString ?? "Автор"
        let term = c.days == 0 ? "навсегда" : "на " + c.title
        let msg = "\(who) не сможет публиковать посты и комментарии \(term). Причина останется в журнале модераторов."
        return ModerationReasonSheet(title: "Бан в ленте", message: msg, reasons: CityFeedModFormat.banReasons,
                                     placeholder: "Причина (необязательно)", submitTitle: "Запретить " + term,
                                     allowEmpty: true) { reason in
            try await ban(days: c.days, reason: reason)
        }
    }

    // MARK: - Запросы

    /// POST /api/admin/feed/{posts|comments}/{id}/decide → {ok, status}.
    private func decide(_ action: String, reason: String?) async throws {
        guard let id = item.id else { return }
        var body: [String: Any?] = ["action": action]
        if let r = reason, !r.isEmpty { body["reason"] = r }
        let r = try await API.shared.post("/api/admin/feed/" + kindPath + "/" + String(id) + "/decide", body: body)
        let newStatus = r["status"].nonEmptyString ?? CityFeedModFormat.statusAfter(action)
        let closed = item["reports"].array.map { CityModFormat.closedReport($0) }
        var fields: [String: JSON] = ["status": .string(newStatus), "reports": .array(closed)]
        if action == "reject" { fields["reject_reason"] = .string(reason ?? "") }
        if action == "publish" {
            fields["reject_reason"] = .string("")
            fields["needs_manual"] = .bool(false)
        }
        item = CityModFormat.patched(item, fields)
        onChanged(item)
    }

    /// POST /api/admin/feed/posts/{id}/pin {pinned} → {pinned}.
    private func setPinned(_ on: Bool) async throws {
        guard let id = item.id else { return }
        let r = try await API.shared.post("/api/admin/feed/posts/" + String(id) + "/pin", body: ["pinned": on])
        item = CityModFormat.patched(item, ["pinned": .bool(r["pinned"].bool ?? on)])
        onChanged(item)
    }

    /// POST /api/admin/feed/users/{id}/ban {days, reason?} → {banned, until, forever}.
    private func ban(days: Int, reason: String) async throws {
        let uid = authorId
        guard uid > 0 else { return }
        var body: [String: Any?] = ["days": days]
        if !reason.isEmpty { body["reason"] = reason }
        let r = try await API.shared.post("/api/admin/feed/users/" + String(uid) + "/ban", body: body)
        let term = CityModFormat.untilText(r["until"].string, forever: r["forever"].boolValue)
        item = CityModFormat.patched(item, ["author_ban": .string("Публикация в ленте закрыта " + term)])
        onUserChanged()
    }

    /// POST /api/admin/feed/users/{id}/unban.
    private func unban() async throws {
        let uid = authorId
        guard uid > 0 else { return }
        try await API.shared.post("/api/admin/feed/users/" + String(uid) + "/unban")
        item = CityModFormat.patched(item, ["author_ban": .null])
        onUserChanged()
    }
}

/// Срок бана в ленте (сервер принимает 1, 7, 30 дней или 0 — навсегда).
struct CityFeedModBanChoice: Identifiable, Hashable {
    let days: Int

    var id: Int { days }

    var title: String {
        days == 0 ? "Навсегда" : Fmt.plural(days, "день", "дня", "дней")
    }

    static let all: [CityFeedModBanChoice] = [1, 7, 30, 0].map { CityFeedModBanChoice(days: $0) }
}

/// Фото поста для просмотра крупно.
struct CityFeedModPhoto: Identifiable {
    let path: String

    var id: String { path }
}

/// Фото крупно на тёмном фоне.
struct CityFeedModPhotoSheet: View {
    let path: String

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                AsyncImageView(path: path, cornerRadius: 0, contentMode: .fit)
                    .accessibilityLabel("Фото поста")
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
        }
    }
}
