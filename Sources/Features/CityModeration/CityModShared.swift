import SwiftUI

/// Общие подписи и мелкие виды разделов «Лента «Мой город»» (/api/admin/feed/*) и
/// «Чат города» (/api/admin/city-chat/*). Подписи — как на сайте
/// (admin/assets/js/admin-city-feed.js и admin-city-chat.js).
enum CityModFormat {
    /// Статус поста, комментария или сообщения. В чате `rejected` — отказ ИИ.
    static func statusLabel(_ s: String?, chat: Bool) -> String {
        switch s ?? "" {
        case "pending": return "На проверке"
        case "published": return "Опубликовано"
        case "rejected": return chat ? "Отклонено ИИ" : "Отклонено"
        case "hidden": return "Скрыто"
        case "deleted": return "Удалено"
        default: return Fmt.statusLabel(s)
        }
    }

    static func statusColor(_ s: String?) -> Color {
        switch s ?? "" {
        case "pending": return Brand.amber
        case "published": return Brand.green
        case "rejected", "hidden": return Brand.red
        default: return Brand.muted
        }
    }

    /// Вердикт ИИ (ai_verdict): подпись или nil.
    static func aiLabel(_ v: String?) -> String? {
        switch v ?? "" {
        case "ok": return "ИИ: чисто"
        case "reject": return "ИИ: нарушение"
        case "manual": return "ИИ: сомневается"
        default: return nil
        }
    }

    static func aiColor(_ v: String?) -> Color {
        switch v ?? "" {
        case "ok": return Brand.green
        case "reject": return Brand.red
        default: return Brand.amber
        }
    }

    /// Кто сделал запись журнала (actor).
    static func actor(_ a: String?) -> String {
        switch a ?? "" {
        case "admin": return "Модератор"
        case "ai": return "ИИ"
        case "system": return "Система"
        case "author": return "Автор"
        default: return a ?? "—"
        }
    }

    /// Действие журнала ленты (feed_moderation_log.action).
    static func feedAction(_ a: String?) -> String {
        switch a ?? "" {
        case "publish": return "Опубликовано"
        case "reject": return "Отклонено"
        case "hide": return "Скрыто"
        case "delete": return "Удалено"
        case "ban": return "Бан"
        case "unban": return "Бан снят"
        case "auto_hide": return "Автоскрытие по жалобам"
        case "edit": return "Правка автором"
        case "pin": return "Закреплён"
        case "unpin": return "Откреплён"
        case "official": return "Официальный пост"
        case "poll_close": return "Опрос закрыт"
        default: return a ?? "—"
        }
    }

    /// Действие журнала чата (chat_mod_log.action).
    static func chatAction(_ a: String?) -> String {
        switch a ?? "" {
        case "publish": return "Опубликовано"
        case "hide": return "Скрыто"
        case "delete": return "Удалено"
        case "mute": return "Мут"
        case "unmute": return "Мут снят"
        case "auto_hide": return "Автоскрытие по жалобам"
        case "ai_reject": return "Отклонено ИИ"
        case "ai_manual": return "ИИ: в ручную очередь"
        case "automute": return "Автомут"
        case "announce": return "Объявление от «Города»"
        case "pin": return "Закреплено"
        case "unpin": return "Откреплено"
        case "edit": return "Правка автором"
        case "room_create": return "Комната создана"
        case "room_update": return "Комната изменена"
        case "room_delete": return "Комната удалена"
        default: return a ?? "—"
        }
    }

    /// Срок бана или мута: «навсегда» (сервер пишет 2099-…) или «до 14 окт, 12:05».
    static func untilText(_ until: String?, forever: Bool = false) -> String {
        if forever { return "навсегда" }
        guard let s = until, !s.isEmpty else { return "—" }
        if let d = Fmt.parseDate(s), Calendar(identifier: .gregorian).component(.year, from: d) >= 2090 {
            return "навсегда"
        }
        return "до " + Fmt.date(s)
    }

    /// Жалоба после решения модератора: сервер закрывает все жалобы на объект.
    static func closedReport(_ r: JSON) -> JSON {
        var o = r.object
        o["open"] = .bool(false)
        return .object(o)
    }

    /// Объект с изменёнными полями.
    static func patched(_ row: JSON, _ fields: [String: JSON]) -> JSON {
        var o = row.object
        for (k, v) in fields { o[k] = v }
        return .object(o)
    }

    /// Открытых жалоб в объекте.
    static func openReports(_ row: JSON) -> Int {
        row["reports"].array.filter { $0["open"].boolValue }.count
    }
}

/// Строка жалобы: причина, комментарий, кто и когда; закрытая — с галочкой.
struct CityModReportLine: View {
    let report: JSON

    private var isOpen: Bool { report["open"].boolValue }

    private var byLine: String {
        let who = report["user_name"].nonEmptyString ?? "аноним"
        return who + ", " + Fmt.date(report["created_at"])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: isOpen ? "flag.fill" : "checkmark")
                    .foregroundColor(isOpen ? Brand.red : Brand.muted)
                    .accessibilityHidden(true)
                Text(report["reason_label"].nonEmptyString ?? "Жалоба")
                    .font(.subheadline.weight(.semibold))
                if !isOpen {
                    Text("закрыта")
                        .font(.caption)
                        .foregroundColor(Brand.muted)
                }
            }
            if let c = report["comment"].nonEmptyString {
                Text(c)
                    .font(.subheadline)
            }
            Text(byLine)
                .font(.caption)
                .foregroundColor(Brand.muted)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// Чип-вкладка (для разделов, где вкладок больше, чем влезает в сегменты).
struct CityModChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(selected ? Brand.accent.opacity(0.15) : Brand.chip)
                .foregroundColor(selected ? Brand.accent : Brand.text)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Плашка-подсказка «объект из уведомления не найден в списке».
struct CityModMissedBanner: View {
    let text: String
    let onClose: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundColor(Brand.blueText)
                .accessibilityHidden(true)
            Text(text)
                .font(.footnote)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.footnote)
                    .foregroundColor(Brand.muted)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Закрыть подсказку")
        }
        .padding(10)
        .background(Brand.blue.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .listRowSeparator(.hidden)
    }
}
