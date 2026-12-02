import SwiftUI

/// Карточка сообщения чата города: текст, комната и город, вердикт ИИ, жалобы,
/// решение и мут автора. Кнопки — как на сайте (admin-city-chat.js):
///  * «Опубликовать» / «Вернуть в чат» — не опубликованное и не удалённое;
///  * «Скрыть» — опубликованное (причина необязательна, пишется в журнал);
///  * «Закрепить в комнате» — опубликованное (прежнее закреплённое открепится);
///  * «Удалить» — с подтверждением: пропадёт у всех, вернуть нельзя;
///  * «Запретить писать…» на 1 час, 24 часа, 7 дней или навсегда; «Снять мут».
/// Администратора замутить нельзя (сервер отвечает 422) — для его сообщений кнопок мута нет.
struct CityChatModDetailView: View {
    let onChanged: (JSON) -> Void
    let onUserChanged: () -> Void

    @State private var item: JSON
    @State private var hideShown = false
    @State private var muteChoice: CityChatModMuteChoice?

    init(item: JSON, onChanged: @escaping (JSON) -> Void, onUserChanged: @escaping () -> Void) {
        self.onChanged = onChanged
        self.onUserChanged = onUserChanged
        _item = State(initialValue: item)
    }

    private var status: String { item["status"].stringValue }
    private var author: JSON { item["author"] }
    private var authorId: Int { author["user_id"].intValue }
    private var mutedUntil: String? { author["muted_until"].nonEmptyString }
    private var verdict: String? { item["ai_verdict"].string }
    /// Мутить можно жителя (не «Город» и не администратора).
    private var canMute: Bool { authorId > 0 && author["kind"].string != "admin" }

    var body: some View {
        List {
            headerSection
            textSection
            if !item["reports"].array.isEmpty {
                reportsSection
            }
            actionsSection
            authorSection
            if let id = item.id {
                Section {
                    NavigationLink(destination: CityChatModMessageLogView(messageId: id)) {
                        Label("История сообщения", systemImage: "clock.arrow.circlepath")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Сообщение #" + item["id"].stringValue)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $hideShown) { hideSheet }
        .sheet(item: $muteChoice) { c in muteSheet(c) }
    }

    // MARK: - Секции

    private var headerSection: some View {
        Section {
            HStack(spacing: 6) {
                StatusBadge(CityModFormat.statusLabel(status, chat: true), color: CityModFormat.statusColor(status))
                if let ai = CityModFormat.aiLabel(verdict) {
                    StatusBadge(ai, color: CityModFormat.aiColor(verdict))
                }
                Spacer(minLength: 0)
            }
            KVRow("Когда", Fmt.date(item["created_at"]))
            KVRow("Комната", item["room_title"].nonEmptyString)
            KVRow("Город", item["city_name"].nonEmptyString)
            if let e = item["edited_at"].nonEmptyString {
                KVRow("Изменено автором", Fmt.date(e))
            }
            if let r = item["ai_reason"].nonEmptyString {
                Text("Вердикт ИИ: " + r)
                    .font(.subheadline)
                    .foregroundColor(Brand.muted)
            }
            if let r = item["reason"].nonEmptyString {
                Text("Причина: " + r)
                    .font(.subheadline)
                    .foregroundColor(Brand.redText)
            }
        }
    }

    private var textSection: some View {
        Section {
            if let reply = item["reply_to_id"].int {
                Text("Ответ на сообщение #" + String(reply))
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
                ActionButton(status == "pending" ? "Опубликовать" : "Вернуть в чат", systemImage: "checkmark.circle",
                             style: .plain, confirm: publishConfirm) {
                    try await decide("publish", reason: nil)
                }
            }
            if status == "published" {
                Button {
                    hideShown = true
                } label: {
                    Label("Скрыть…", systemImage: "eye.slash")
                }
                ActionButton("Закрепить в комнате", systemImage: "pin", style: .plain, confirm: pinConfirm) {
                    try await pin()
                }
            }
            if status != "deleted" {
                ActionButton("Удалить", systemImage: "trash", role: .destructive, style: .plain,
                             confirm: ConfirmAction(title: "Удалить сообщение?", message: "Оно пропадёт у всех, вернуть нельзя.",
                                                    confirmLabel: "Удалить", destructive: true)) {
                    try await decide("delete", reason: nil)
                }
            } else {
                Text("Удалено — вернуть нельзя.")
                    .foregroundColor(Brand.muted)
            }
        } header: {
            Text("Решение")
        } footer: {
            Text("Любое решение закрывает все жалобы на это сообщение.")
        }
    }

    private var authorSection: some View {
        Section {
            KVRow("Имя", author["name"].nonEmptyString)
            if authorId > 0 {
                KVRow("Номер", "#" + String(authorId))
            }
            if author["kind"].string == "admin" {
                KVRow("Кто", "Администратор")
            }
            if let m = mutedUntil {
                Text("В муте " + CityModFormat.untilText(m))
                    .font(.subheadline)
                    .foregroundColor(Brand.redText)
            }
            if canMute {
                Menu {
                    ForEach(CityChatModMuteChoice.all) { c in
                        Button(c.title) { muteChoice = c }
                    }
                } label: {
                    Label("Запретить писать…", systemImage: "speaker.slash")
                }
                if mutedUntil != nil {
                    ActionButton("Снять мут", systemImage: "speaker.wave.2", style: .plain,
                                 confirm: ConfirmAction(title: "Снять мут?", message: "Автор снова сможет писать в чат города.",
                                                        confirmLabel: "Снять")) {
                        try await unmute()
                    }
                }
            }
        } header: {
            Text("Автор")
        }
    }

    // MARK: - Подтверждения и листы

    private var publishConfirm: ConfirmAction? {
        guard status != "pending" else { return nil }
        return ConfirmAction(title: "Вернуть в чат?", message: "Сообщение снова увидят все в комнате.",
                             confirmLabel: "Вернуть")
    }

    private var pinConfirm: ConfirmAction {
        let room = item["room_title"].nonEmptyString ?? "комнате"
        return ConfirmAction(title: "Закрепить в «\(room)»?", message: "Прежнее закреплённое сообщение открепится.",
                             confirmLabel: "Закрепить")
    }

    private var hideSheet: some View {
        ModerationReasonSheet(title: "Скрыть сообщение", message: "Сообщение пропадёт из чата. Вернуть можно кнопкой «Вернуть в чат».",
                              reasons: CityChatModFormat.reasons, placeholder: "Причина (необязательно, для журнала)",
                              submitTitle: "Скрыть", allowEmpty: true) { reason in
            try await decide("hide", reason: reason)
        }
    }

    private func muteSheet(_ c: CityChatModMuteChoice) -> some View {
        let who = author["name"].nonEmptyString ?? "Автор"
        let term = c.hours == 0 ? "навсегда" : "на " + c.title
        let msg = "\(who) не сможет писать в чат города \(term). Причина останется в журнале."
        return ModerationReasonSheet(title: "Мут в чате", message: msg, reasons: CityChatModFormat.reasons,
                                     placeholder: "Причина (необязательно)", submitTitle: "Запретить " + term,
                                     allowEmpty: true) { reason in
            try await mute(hours: c.hours, reason: reason)
        }
    }

    // MARK: - Запросы

    /// POST /api/admin/city-chat/messages/{id}/decide {action, reason?} → {ok, status}.
    private func decide(_ action: String, reason: String?) async throws {
        guard let id = item.id else { return }
        var body: [String: Any?] = ["action": action]
        if let r = reason, !r.isEmpty { body["reason"] = r }
        let r = try await API.shared.post("/api/admin/city-chat/messages/" + String(id) + "/decide", body: body)
        let newStatus = r["status"].nonEmptyString ?? CityChatModMuteChoice.statusAfter(action)
        let closed = item["reports"].array.map { CityModFormat.closedReport($0) }
        var fields: [String: JSON] = ["status": .string(newStatus), "reports": .array(closed)]
        if action == "publish" { fields["reason"] = .string("") }
        item = CityModFormat.patched(item, fields)
        onChanged(item)
    }

    /// POST /api/admin/city-chat/rooms/{room_id}/pin {message_id} → {pinned_message_id}.
    private func pin() async throws {
        guard let id = item.id, let room = item["room_id"].int, room > 0 else { return }
        try await API.shared.post("/api/admin/city-chat/rooms/" + String(room) + "/pin", body: ["message_id": id])
    }

    /// POST /api/admin/city-chat/users/{id}/mute {hours, reason?} → {muted, until, forever}.
    private func mute(hours: Int, reason: String) async throws {
        let uid = authorId
        guard uid > 0 else { return }
        var body: [String: Any?] = ["hours": hours]
        if !reason.isEmpty { body["reason"] = reason }
        let r = try await API.shared.post("/api/admin/city-chat/users/" + String(uid) + "/mute", body: body)
        var a = author.object
        a["muted_until"] = .string(r["until"].stringValue)
        item = CityModFormat.patched(item, ["author": .object(a)])
        onUserChanged()
    }

    /// POST /api/admin/city-chat/users/{id}/unmute.
    private func unmute() async throws {
        let uid = authorId
        guard uid > 0 else { return }
        try await API.shared.post("/api/admin/city-chat/users/" + String(uid) + "/unmute")
        var a = author.object
        a["muted_until"] = .null
        item = CityModFormat.patched(item, ["author": .object(a)])
        onUserChanged()
    }
}

/// Срок мута в чате (сервер принимает 1, 24, 168 часов или 0 — навсегда).
struct CityChatModMuteChoice: Identifiable, Hashable {
    let hours: Int

    var id: Int { hours }

    var title: String {
        switch hours {
        case 0: return "Навсегда"
        case 1: return "1 час"
        case 24: return "24 часа"
        case 168: return "7 дней"
        default: return Fmt.plural(hours, "час", "часа", "часов")
        }
    }

    static let all: [CityChatModMuteChoice] = [1, 24, 168, 0].map { CityChatModMuteChoice(hours: $0) }

    /// Статус после действия, если сервер его не прислал.
    static func statusAfter(_ action: String) -> String {
        switch action {
        case "publish": return "published"
        case "hide": return "hidden"
        case "delete": return "deleted"
        default: return ""
        }
    }
}
