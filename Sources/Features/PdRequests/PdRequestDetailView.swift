import SwiftUI

/// Окно, которое открыто поверх карточки запроса (один `.sheet(item:)` на экран).
private enum PdRequestSheet: Identifiable {
    case answer
    case reject
    case extend
    case share(SharedFile)

    var id: String {
        switch self {
        case .answer: return "answer"
        case .reject: return "reject"
        case .extend: return "extend"
        case .share(let f): return "share-\(f.id.uuidString)"
        }
    }
}

/// Карточка запроса по персональным данным: кто и что просит, срок ответа, история,
/// действия «Взять в работу» / «Ответить» / «Отказать» / «Продлить срок» / «Выгрузить данные».
///
/// Доступность действий — по флагам сервера can_take / can_answer / can_extend / can_export.
/// 409 («Запрос уже в статусе …») — карточка перечитывается: его обработал другой админ.
struct PdRequestDetailView: View {
    let id: Int
    let model: PagedListModel?

    @StateObject private var loader: ObjectLoader
    @State private var sheet: PdRequestSheet?

    init(id: Int, model: PagedListModel? = nil) {
        self.id = id
        self.model = model
        _loader = StateObject(wrappedValue: ObjectLoader(path: "/api/admin/pd-requests/\(id)"))
    }

    private var c: JSON { loader.data }

    var body: some View {
        AsyncContent(state: loader.state, retry: { await loader.load() }) {
            content
        }
        .navigationTitle("Запрос №\(id)")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loader.loadIfNeeded() }
        .sheet(item: $sheet) { s in sheetContent(s) }
    }

    private var content: some View {
        List {
            if let e = loader.lastRefreshError {
                ErrorBanner(message: e, retry: { Task { await loader.load() } })
                    .listRowSeparator(.hidden)
            }
            mainSection
            userSection
            termSection
            answerSection
            actionsSection
            historySection
        }
        .refreshable { await loader.load() }
    }

    // MARK: - Секции

    private var mainSection: some View {
        Section {
            HStack {
                Text(Fmt.date(c["created_at"]))
                    .font(.caption)
                    .foregroundColor(Brand.muted)
                Spacer()
                StatusBadge(PdRequestsFormat.statusLabel(c), color: PdRequestsFormat.statusColor(c))
            }
            Text(PdRequestsFormat.typeLabel(c))
                .font(.headline)
            if let t = c["details"].nonEmptyString {
                Text(t)
                    .font(.body)
                    .textSelection(.enabled)
            }
        }
    }

    private var userSection: some View {
        Section("Заявитель") {
            userNameRow
            if let phone = c["user"]["phone"].nonEmptyString {
                phoneRow(phone)
            }
            if let email = c["user"]["email"].nonEmptyString {
                KVRow("Почта", email, copyable: true)
            }
        }
    }

    @ViewBuilder
    private var userNameRow: some View {
        let name = c["user"]["name"].nonEmptyString ?? "—"
        if let uid = c["user"]["id"].int, uid > 0 {
            NavigationLink(destination: UserDetailView(id: uid)) {
                KVRow("Имя", name)
            }
        } else {
            KVRow("Имя", name)
        }
    }

    @ViewBuilder
    private func phoneRow(_ phone: String) -> some View {
        if let url = Fmt.phoneURL(phone) {
            Link(destination: url) {
                KVRow("Телефон", Fmt.phone(phone))
            }
        } else {
            KVRow("Телефон", Fmt.phone(phone), copyable: true)
        }
    }

    private var termSection: some View {
        Section("Срок и обработка") {
            if let due = c["due_at"].nonEmptyString {
                KVRow("Ответить до", Fmt.day(due))
            }
            if let o = c["due_original"].nonEmptyString, c["extended"].boolValue {
                KVRow("Исходный срок", Fmt.day(o))
            }
            if let d = PdRequestsFormat.deadlineText(c) {
                Text(d)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(c["overdue"].boolValue ? Brand.red : Brand.amber)
            }
            if c["extended"].boolValue {
                KVRow("Срок продлён", Fmt.date(c["extended_at"]))
                if let r = c["extend_reason"].nonEmptyString {
                    KVRow("Причина продления", r)
                }
            }
            if let who = c["taken_by"].nonEmptyString {
                KVRow("Взял в работу", "\(who) · \(Fmt.date(c["taken_at"]))")
            }
            if let closed = c["closed_at"].nonEmptyString {
                KVRow("Закрыт", Fmt.date(closed))
            }
        }
    }

    @ViewBuilder
    private var answerSection: some View {
        if let a = c["answer"].nonEmptyString {
            Section {
                Text(a)
                    .font(.body)
                    .textSelection(.enabled)
                if let who = c["answered_by"].nonEmptyString {
                    Text("Ответил: \(who)")
                        .font(.caption)
                        .foregroundColor(Brand.muted)
                }
            } header: {
                Text("Ответ жителю")
            }
        }
    }

    @ViewBuilder
    private var actionsSection: some View {
        if canAnyAction {
            Section {
                if c["can_take"].boolValue {
                    ActionButton("Взять в работу", systemImage: "hourglass", style: .bordered,
                                 successMessage: "Запрос взят в работу", fullWidth: true) {
                        try await send("take", [:])
                    }
                }
                if c["can_answer"].boolValue {
                    Button { sheet = .answer } label: {
                        Label("Ответить", systemImage: "text.bubble")
                    }
                    Button(role: .destructive) { sheet = .reject } label: {
                        Label("Отказать", systemImage: "xmark")
                    }
                }
                if c["can_extend"].boolValue {
                    Button { sheet = .extend } label: {
                        Label("Продлить срок", systemImage: "calendar.badge.plus")
                    }
                }
                if c["can_export"].boolValue {
                    ActionButton("Выгрузить данные", systemImage: "square.and.arrow.up", style: .bordered,
                                 fullWidth: true) {
                        try await exportData()
                    }
                }
            } footer: {
                if c["can_extend"].boolValue {
                    Text("Срок можно продлить один раз — на 5 рабочих дней.")
                }
            }
        }
    }

    private var canAnyAction: Bool {
        c["can_take"].boolValue || c["can_answer"].boolValue || c["can_extend"].boolValue || c["can_export"].boolValue
    }

    @ViewBuilder
    private var historySection: some View {
        let rows = c["history"].array
        if !rows.isEmpty {
            Section("История") {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, h in
                    historyRow(h)
                }
            }
        }
    }

    private func historyRow(_ h: JSON) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(h["label"].nonEmptyString ?? h["action"].stringValue)
                .font(.subheadline.weight(.semibold))
            Text(historyMeta(h))
                .font(.caption)
                .foregroundColor(Brand.muted)
            if let n = h["note"].nonEmptyString {
                Text(n)
                    .font(.caption)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 2)
    }

    private func historyMeta(_ h: JSON) -> String {
        let when = Fmt.date(h["at"])
        if let a = h["admin"].nonEmptyString { return "\(when) · \(a)" }
        return when
    }

    // MARK: - Окна

    @ViewBuilder
    private func sheetContent(_ s: PdRequestSheet) -> some View {
        switch s {
        case .answer:
            TextInputSheet(title: "Ответ жителю", message: "Текст получит житель в разделе «Мои данные».",
                           placeholder: "Что сделано по запросу…", multiline: true,
                           submitTitle: "Отправить ответ", minLength: 3) { text in
                try await send("answer", ["answer": text])
            }
        case .reject:
            TextInputSheet(title: "Отказать в запросе", message: "Причину отказа увидит житель.",
                           placeholder: "Например: данные нужны по закону", multiline: true,
                           submitTitle: "Отказать", minLength: 3, destructive: true) { text in
                try await send("reject", ["reason": text])
            }
        case .extend:
            TextInputSheet(title: "Продлить срок", message: "Один раз, на 5 рабочих дней. Житель получит уведомление.",
                           placeholder: "Почему нужно больше времени", multiline: true,
                           submitTitle: "Продлить", minLength: 3) { text in
                try await send("extend", ["reason": text])
            }
        case .share(let f):
            ShareSheet(items: [f.url])
        }
    }

    // MARK: - Действия

    /// POST действия. Ответ — обновлённая карточка. 409/404 — запрос уже изменён или удалён: перечитываем.
    private func send(_ action: String, _ body: [String: Any?]) async throws {
        do {
            let r = try await API.shared.post("/api/admin/pd-requests/\(id)/\(action)", body: body)
            await applyResult(r)
        } catch {
            if let e = error as? APIError, e.status == 409 || e.status == 404 {
                await loader.load()
                await model?.refresh()
            }
            throw error
        }
    }

    private func applyResult(_ r: JSON) async {
        if r.isObject && r["id"].int != nil {
            // Карточка из ответа — сразу; история может прийти только с GET — перечитываем.
            loader.set(r)
            replaceOrRemove(r)
            await loader.load()
        } else {
            await loader.load()
            await model?.refresh()
        }
        Task { await Notifier.shared.refresh(force: true) }
    }

    /// Строка списка: обновить; если запрос закрыт (done/rejected), а фильтр показывает только открытые — убрать.
    private func replaceOrRemove(_ r: JSON) {
        guard let m = model else { return }
        let st = r["status"].stringValue
        let closed = st == "done" || st == "rejected"
        let f = m.filter("status") ?? ""
        if closed && (f == "open" || f == "new" || f == "in_progress") {
            m.remove(id: id)
        } else {
            m.replace(r)
        }
    }

    /// Выгрузка данных жителя (только запрос «Доступ к данным») → системное меню «Поделиться».
    private func exportData() async throws {
        let url = try await API.shared.download("/api/admin/pd-requests/\(id)/export")
        sheet = .share(SharedFile(url: url))
    }
}
