import SwiftUI

/// Окна раздела: один `.sheet(item:)` на вид (два `.sheet` на одной вью не работают).
enum VisitsSheet: Identifiable {
    case shops
    case file(SharedFile)

    var id: String {
        switch self {
        case .shops: return "shops"
        case .file(let f): return "file-" + f.id.uuidString
        }
    }
}

/// Раздел «Посещения»: счётчик посещений площадки (по всей площадке и по выбранному заведению).
/// GET /api/v1/admin/visits (+ `top_shops`, `by_city`, `live_now`), выбор заведения — /api/v1/admin/visits/shops.
/// Экран НЕ содержит NavigationStack (его даёт «Ещё»). `openId` не используется.
struct VisitsRootView: View {
    let openId: Int?

    @StateObject private var model = VisitsModel()
    @State private var sheet: VisitsSheet?
    @State private var exporting = false
    @State private var exportError: String?

    init(openId: Int? = nil) {
        self.openId = openId
    }

    var body: some View {
        list
            .navigationTitle("Посещения")
            .task { await model.loadIfNeeded() }
            .onChange(of: model.period) { p in periodChanged(p) }
            .onChange(of: model.group) { _ in reload(reset: false) }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        startExport()
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(model.data.isNull || exporting)
                    .accessibilityLabel("Выгрузить в Excel")
                }
            }
            .sheet(item: $sheet) { s in
                sheetContent(s)
            }
            .alert("Не получилось", isPresented: exportErrorShown) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(exportError ?? "")
            }
    }

    private var exportErrorShown: Binding<Bool> {
        Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })
    }

    // MARK: - Список

    private var list: some View {
        List {
            controlsSection
            statusSection
            if !model.data.isNull {
                VisitsBlocksA(d: model.data, scopeShop: model.shop != nil)
                VisitsBlocksB(d: model.data, scopeShop: model.shop != nil, onPick: pick)
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await model.load(reset: false) }
    }

    private var controlsSection: some View {
        Section {
            Picker("Период", selection: $model.period) {
                ForEach(VisitsFmt.periods) { o in
                    Text(o.label).tag(o.value)
                }
            }
            .pickerStyle(.menu)
            Picker("Группировка графика", selection: $model.group) {
                ForEach(VisitsFmt.groups) { o in
                    Text(o.label).tag(o.value)
                }
            }
            .pickerStyle(.menu)
            Button {
                sheet = .shops
            } label: {
                HStack {
                    Text("Заведение")
                        .foregroundColor(Brand.text)
                    Spacer(minLength: 8)
                    Text(model.shop?.name ?? "Вся площадка")
                        .foregroundColor(Brand.muted)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundColor(Brand.muted)
                }
            }
            if model.shop != nil {
                Button("Показать всю площадку") {
                    clearShop()
                }
            }
        } header: {
            Text("Показать")
        }
    }

    @ViewBuilder
    private var statusSection: some View {
        if model.state == .loading || model.state == .idle {
            Section {
                HStack {
                    Spacer()
                    ProgressView("Загрузка…")
                    Spacer()
                }
            }
        } else if case .failed(let msg) = model.state {
            Section {
                ErrorBanner(message: msg, retry: { reload(reset: false) })
            }
        } else if let e = model.refreshError {
            Section {
                ErrorBanner(message: e, retry: { reload(reset: false) })
            }
        } else if model.refreshing {
            Section {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
            }
        }
    }

    // MARK: - Действия

    private func periodChanged(_ p: String) {
        let g = VisitsFmt.defaultGroup(for: p)
        if model.group != g {
            model.group = g
        } else {
            reload(reset: false)
        }
    }

    private func reload(reset: Bool) {
        Task { await model.load(reset: reset) }
    }

    private func pick(_ s: VisitsShopRef) {
        model.shop = s
        reload(reset: true)
    }

    private func clearShop() {
        model.shop = nil
        reload(reset: true)
    }

    private func startExport() {
        if exporting { return }
        exporting = true
        Task { await runExport() }
    }

    private func runExport() async {
        defer { exporting = false }
        do {
            let url = try await API.shared.download("/api/admin/visits/export", query: model.exportQuery())
            sheet = .file(SharedFile(url: url))
        } catch {
            if !APIError.isCancellation(error) {
                exportError = VisitsFmt.errorText(error)
            }
        }
    }

    @ViewBuilder
    private func sheetContent(_ s: VisitsSheet) -> some View {
        switch s {
        case .shops:
            VisitsShopPickerSheet(period: model.period, current: model.shop, onPick: { ref in
                sheet = nil
                if let r = ref { pick(r) } else { clearShop() }
            })
        case .file(let f):
            ShareSheet(items: [f.url])
        }
    }
}

/// Выбор заведения: поиск, сортировка (просмотры / уникальные / заказы / конверсия / название), «Вся площадка».
struct VisitsShopPickerSheet: View {
    let period: String
    let current: VisitsShopRef?
    /// nil — «Вся площадка».
    let onPick: (VisitsShopRef?) -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = VisitsShopsModel()

    private static let sorts: [PickerOption] = [
        PickerOption(value: "views", label: "По просмотрам"),
        PickerOption(value: "uniques", label: "По уникальным"),
        PickerOption(value: "orders", label: "По заказам"),
        PickerOption(value: "conversion", label: "По конверсии"),
        PickerOption(value: "name", label: "По названию"),
    ]

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Заведение")
                .navigationBarTitleDisplayMode(.inline)
                .searchable(text: $model.query, placement: .navigationBarDrawer(displayMode: .always),
                            prompt: "Название заведения")
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button("Закрыть") { dismiss() }
                    }
                }
        }
        .task(id: model.query) { await searchTask() }
        .onChange(of: model.sort) { _ in reload() }
    }

    private func reload() {
        model.period = period
        Task { await model.reload() }
    }

    /// Первая загрузка — сразу, дальше при вводе — с паузой 0,4 с (прежний ввод отменяется).
    private func searchTask() async {
        model.period = period
        if model.state != .idle {
            try? await Task.sleep(nanoseconds: 400_000_000)
            if Task.isCancelled { return }
        }
        await model.reload()
    }

    private var content: some View {
        List {
            Section {
                Button {
                    onPick(nil)
                } label: {
                    HStack {
                        Text("Вся площадка")
                            .foregroundColor(Brand.text)
                        Spacer()
                        if current == nil {
                            Image(systemName: "checkmark")
                                .foregroundColor(Brand.accent)
                        }
                    }
                }
                Picker("Сортировка", selection: $model.sort) {
                    ForEach(VisitsShopPickerSheet.sorts) { o in
                        Text(o.label).tag(o.value)
                    }
                }
                .pickerStyle(.menu)
            }
            resultSection
        }
        .listStyle(.insetGrouped)
    }

    @ViewBuilder
    private var resultSection: some View {
        switch model.state {
        case .idle, .loading:
            Section {
                HStack {
                    Spacer()
                    ProgressView("Загрузка…")
                    Spacer()
                }
            }
        case .failed(let msg):
            Section {
                ErrorBanner(message: msg, retry: { reload() })
            }
        case .empty(let text):
            Section {
                Text(text ?? "Заведений не найдено")
                    .foregroundColor(Brand.muted)
            }
        case .loaded:
            shopsSection
        }
    }

    private var shopsSection: some View {
        Section {
            ForEach(model.items) { row in
                Button {
                    onPick(VisitsShopRef(id: row.id, name: row.name))
                } label: {
                    shopLine(row)
                }
                .task { await model.loadMoreIfNeeded(current: row) }
            }
            if model.loadingMore {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
            }
            if let e = model.moreError {
                ErrorBanner(message: e)
            }
        } header: {
            Text("Заведения за период")
        }
    }

    private func shopLine(_ row: VisitsShopRow) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(row.name)
                    .font(.subheadline)
                    .foregroundColor(Brand.text)
                    .lineLimit(2)
                if !row.city.isEmpty {
                    Text(row.city)
                        .font(.caption)
                        .foregroundColor(Brand.muted)
                }
                Text(stats(row))
                    .font(.caption)
                    .foregroundColor(Brand.muted)
            }
            Spacer(minLength: 8)
            if current?.id == row.id {
                Image(systemName: "checkmark")
                    .foregroundColor(Brand.accent)
            }
        }
    }

    private func stats(_ r: VisitsShopRow) -> String {
        var s = "Просмотры \(Fmt.number(r.views)) · уник. \(Fmt.number(r.uniques)) · заказы \(Fmt.number(r.orders))"
        if let c = r.conversion { s += " · \(c)" }
        return s
    }
}
