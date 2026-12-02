import SwiftUI

/// Раздел «Персональные данные»: запросы жителей по 152-ФЗ (доступ, исправление, удаление,
/// отзыв согласия, ограничение). Админ берёт запрос в работу, отвечает, отказывает,
/// один раз продлевает срок и выгружает данные (только для запроса на доступ).
///
/// Ручки: GET /api/admin/pd-requests?status=all|new|in_progress|closed|open|overdue&page&per
/// → {items, total, page, pages, counts{new, in_progress, closed, overdue, attention}};
/// GET /{id} (+ history), POST /{id}/take|answer|reject|extend, GET /{id}/export.
///
/// `openId` — номер запроса из push pd_request: его карточка открывается сразу.
struct PdRequestsRootView: View {
    let openId: Int?

    @StateObject private var model = PagedListModel(path: "/api/admin/pd-requests", searchParam: nil,
                                                    filters: ["status": "open"],
                                                    perPage: (param: "per", value: 30))
    @State private var deepLinkActive = false
    @State private var didOpen = false

    init(openId: Int? = nil) {
        self.openId = openId
    }

    var body: some View {
        AdminListScreen(AdminSection.pdRequests.title, model: model, searchPrompt: nil,
                        filters: [statusFilter],
                        emptyText: "Запросов нет",
                        header: AnyView(countsHeader),
                        row: { item in PdRequestsRow(item: item) },
                        destination: { item in PdRequestDetailView(id: item.id ?? 0, model: model) })
            .navigationDestination(isPresented: $deepLinkActive) {
                PdRequestDetailView(id: openId ?? 0, model: model)
            }
            .onAppear {
                guard !didOpen else { return }
                didOpen = true
                if openId != nil { deepLinkActive = true }
            }
    }

    private var counts: JSON { model.lastData["counts"] }

    private func withCount(_ label: String, _ key: String) -> String {
        guard let n = counts[key].int else { return label }
        return "\(label) (\(n))"
    }

    private var statusFilter: ListFilter {
        ListFilter(key: "status", title: "Статус", options: [
            PickerOption(value: "open", label: "Открытые"),
            PickerOption(value: "new", label: withCount("Новые", "new")),
            PickerOption(value: "in_progress", label: withCount("В работе", "in_progress")),
            PickerOption(value: "overdue", label: withCount("Просроченные", "overdue")),
            PickerOption(value: "closed", label: withCount("Закрытые", "closed")),
        ], allLabel: nil)
    }

    @ViewBuilder
    private var countsHeader: some View {
        if let line = headerLine {
            Text(line)
                .font(.caption)
                .foregroundColor(Brand.muted)
                .listRowSeparator(.hidden)
        }
    }

    private var headerLine: String? {
        let c = counts
        guard c.isObject else { return nil }
        let attention = c["attention"].intValue
        let overdue = c["overdue"].intValue
        var parts: [String] = []
        if attention > 0 { parts.append("Требуют внимания: \(attention)") }
        if overdue > 0 { parts.append("просрочено: \(overdue)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Подписи раздела «Персональные данные».
enum PdRequestsFormat {
    static func statusLabel(_ item: JSON) -> String {
        if let l = item["status_label"].nonEmptyString { return l }
        switch item["status"].stringValue {
        case "new": return "Новый"
        case "in_progress": return "В работе"
        case "done": return "Выполнен"
        case "rejected": return "Отказ"
        default: return Fmt.statusLabel(item["status"].string)
        }
    }

    static func statusColor(_ item: JSON) -> Color {
        switch item["status"].stringValue {
        case "new": return Brand.amber
        case "in_progress": return Brand.blue
        case "done": return Brand.green
        default: return Brand.muted
        }
    }

    static func typeLabel(_ item: JSON) -> String {
        if let l = item["type_label"].nonEmptyString { return l }
        switch item["type"].stringValue {
        case "access": return "Доступ к данным"
        case "rectify": return "Исправление данных"
        case "delete": return "Удаление данных"
        case "withdraw": return "Отзыв согласия"
        case "restrict": return "Ограничение обработки"
        default: return "Запрос"
        }
    }

    /// «Осталось 3 дн.» / «Просрочен» / nil (срока нет или запрос закрыт).
    static func deadlineText(_ item: JSON) -> String? {
        let status = item["status"].stringValue
        if status == "done" || status == "rejected" { return nil }
        if item["overdue"].boolValue { return "Срок ответа вышел" }
        if let d = item["days_left"].int { return d <= 0 ? "Срок ответа сегодня" : "Осталось дней: \(d)" }
        return nil
    }

    static func userLine(_ item: JSON) -> String {
        let u = item["user"]
        let name = u["name"].nonEmptyString ?? "Без имени"
        if let p = u["phone"].nonEmptyString { return "\(name) · \(Fmt.phone(p))" }
        return name
    }
}

/// Строка запроса: вид, статус, кто обратился, срок.
struct PdRequestsRow: View {
    let item: JSON

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(PdRequestsFormat.typeLabel(item))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Spacer()
                StatusBadge(PdRequestsFormat.statusLabel(item), color: PdRequestsFormat.statusColor(item))
            }
            if let t = item["details"].nonEmptyString {
                Text(t)
                    .font(.caption)
                    .foregroundColor(Brand.text)
                    .lineLimit(2)
            }
            Text("№\(item["id"].stringValue) · \(Fmt.date(item["created_at"]))")
                .font(.caption)
                .foregroundColor(Brand.muted)
            Text(PdRequestsFormat.userLine(item))
                .font(.caption)
                .foregroundColor(Brand.muted)
                .lineLimit(1)
            if let d = PdRequestsFormat.deadlineText(item) {
                Text(d)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(item["overdue"].boolValue ? Brand.red : Brand.amber)
            }
        }
        .padding(.vertical, 2)
    }
}
