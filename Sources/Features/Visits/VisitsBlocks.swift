import SwiftUI

// Блоки отчёта «Посещения». Каждый блок — Section внутри List; пустой блок не показывается.
// Все значения читаются из JSON толерантно (нет поля → 0 / «—» / блок скрыт).

// MARK: - Мелкие элементы

/// Строка «подпись — число» с полосой доли.
struct VisitsBarRow: View {
    let title: String
    let value: Int
    let maxValue: Int
    let extra: String?

    private var fraction: CGFloat {
        if maxValue <= 0 || value <= 0 { return 0 }
        return Swift.min(1, CGFloat(value) / CGFloat(maxValue))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(.subheadline)
                    .foregroundColor(Brand.text)
                    .lineLimit(2)
                Spacer(minLength: 8)
                if let e = extra {
                    Text(e)
                        .font(.caption)
                        .foregroundColor(Brand.muted)
                }
                Text(Fmt.number(value))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundColor(Brand.text)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Brand.chip)
                    Capsule().fill(Brand.accent)
                        .frame(width: g.size.width * fraction)
                }
            }
            .frame(height: 6)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// Блок из строк с полосами (устройства, источники, запросы, метки, города…).
struct VisitsBarsBlock: View {
    let title: String
    let rows: [VisitsRow]
    let footer: String?

    private var maxValue: Int {
        rows.reduce(0) { Swift.max($0, $1.value) }
    }

    @ViewBuilder
    private var footerText: some View {
        if let f = footer { Text(f) }
    }

    var body: some View {
        if rows.isEmpty {
            EmptyView()
        } else {
            Section {
                ForEach(rows) { r in
                    VisitsBarRow(title: r.title, value: r.value, maxValue: maxValue, extra: r.extra)
                }
            } header: {
                Text(title)
            } footer: {
                footerText
            }
        }
    }
}

/// Строка «подпись — число + изменение к прошлому периоду».
struct VisitsStatRow: View {
    let title: String
    let value: String
    let change: String?
    let changeColor: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .font(.subheadline)
                .foregroundColor(Brand.muted)
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(value)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                    .foregroundColor(Brand.text)
                if let c = change {
                    Text("\(c) к прошлому периоду")
                        .font(.caption)
                        .foregroundColor(changeColor)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Столбики (график по дням, по часам).
struct VisitsColumns: View {
    let values: [Int]
    let height: CGFloat
    let color: Color

    private var top: Int {
        values.reduce(0) { Swift.max($0, $1) }
    }

    private func barHeight(_ v: Int) -> CGFloat {
        if top <= 0 || v <= 0 { return 2 }
        return Swift.max(2, height * CGFloat(v) / CGFloat(top))
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: values.count > 60 ? 0 : 1) {
            ForEach(values.indices, id: \.self) { i in
                Rectangle()
                    .fill(color.opacity(values[i] > 0 ? 1 : 0.25))
                    .frame(height: barHeight(values[i]))
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: height, alignment: .bottom)
        .accessibilityHidden(true)
    }
}

/// Подписи часов строго над колонками: та же сетка из 24 ячеек (spacing 1), что у столбиков и карты.
struct VisitsHourAxis: View {
    let leading: CGFloat
    private static let marks: Set<Int> = [0, 6, 12, 18, 23]

    var body: some View {
        HStack(spacing: 1) {
            if leading > 0 { Color.clear.frame(width: leading) }
            ForEach(0..<24, id: \.self) { h in
                Text(Self.marks.contains(h) ? VisitsFmt.hourLabelText(h) : "")
                    .font(.caption2)
                    .foregroundColor(Brand.muted)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(maxWidth: .infinity)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Тепловая карта «день недели × час» (7×24).
struct VisitsHeatmap: View {
    let grid: [[Int]]

    private var top: Int {
        var m = 0
        for row in grid {
            for v in row { m = Swift.max(m, v) }
        }
        return m
    }

    private func cell(_ r: Int, _ h: Int) -> Int {
        if r < grid.count && h < grid[r].count { return grid[r][h] }
        return 0
    }

    private func cellColor(_ v: Int) -> Color {
        if v <= 0 || top <= 0 { return Brand.chip }
        let f = Double(v) / Double(top)
        return Brand.accent.opacity(0.15 + 0.85 * f)
    }

    var body: some View {
        VStack(spacing: 2) {
            ForEach(0..<7, id: \.self) { r in
                HStack(spacing: 1) {
                    Text(VisitsFmt.dow(r + 1))
                        .font(.caption2)
                        .foregroundColor(Brand.muted)
                        .frame(width: 22, alignment: .leading)
                    ForEach(0..<24, id: \.self) { h in
                        Rectangle()
                            .fill(cellColor(cell(r, h)))
                            .frame(height: 14)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            VisitsHourAxis(leading: 22)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Тепловая карта просмотров по дням недели и часам")
    }
}

// MARK: - Блоки, часть 1

struct VisitsBlocksA: View {
    let d: JSON
    let scopeShop: Bool

    var body: some View {
        VisitsLiveBlock(d: d)
        VisitsPageBlock(d: d, scopeShop: scopeShop)
        VisitsSeriesBlock(d: d)
        VisitsDevicesBlock(d: d)
        VisitsSourcesBlock(d: d)
        VisitsWhenBlock(d: d)
        VisitsVisitorsBlock(d: d)
    }
}

/// «Сейчас на сайте и в приложениях» — уникальные за последние 5 минут (live_now).
struct VisitsLiveBlock: View {
    let d: JSON

    var body: some View {
        if let n = d["live_now"].int {
            Section {
                HStack {
                    Text("Человек за последние 5 минут")
                        .font(.subheadline)
                        .foregroundColor(Brand.muted)
                    Spacer()
                    Text(Fmt.number(n))
                        .font(.title2.weight(.bold))
                        .monospacedDigit()
                        .foregroundColor(Brand.greenText)
                }
                .accessibilityElement(children: .combine)
            } header: {
                Text("Сейчас на сайте и в приложениях")
            }
        }
    }
}

/// «Страница заведения»: просмотры, уникальные, изменение к прошлому периоду.
struct VisitsPageBlock: View {
    let d: JSON
    let scopeShop: Bool

    var body: some View {
        Section {
            VisitsStatRow(title: "Просмотры", value: Fmt.number(d["totals"]["views"].intValue),
                          change: VisitsFmt.change(d["compare"]["views_change_pct"]),
                          changeColor: VisitsFmt.changeColor(d["compare"]["views_change_pct"]))
            VisitsStatRow(title: "Уникальные посетители", value: Fmt.number(d["totals"]["uniques"].intValue),
                          change: VisitsFmt.change(d["compare"]["uniques_change_pct"]),
                          changeColor: VisitsFmt.changeColor(d["compare"]["uniques_change_pct"]))
        } header: {
            Text(scopeShop ? "Страница заведения" : "Страницы заведений — вся площадка")
        } footer: {
            footerText
        }
    }

    @ViewBuilder
    private var footerText: some View {
        if let p = VisitsFmt.periodText(d["period"]) {
            Text("Период: \(p)")
        }
    }
}

/// График по дням (неделям, месяцам).
struct VisitsSeriesBlock: View {
    let d: JSON

    private var series: [JSON] { d["series"].array }

    private var title: String {
        switch d["period"]["group"].string ?? "day" {
        case "week": return "Просмотры по неделям"
        case "month": return "Просмотры по месяцам"
        default: return "Просмотры по дням"
        }
    }

    @ViewBuilder
    private var axis: some View {
        if let f = series.first, let l = series.last {
            HStack {
                Text(Fmt.day(f["date"].string))
                Spacer()
                Text(Fmt.day(l["date"].string))
            }
            .font(.caption2)
            .foregroundColor(Brand.muted)
        }
    }

    var body: some View {
        if series.count > 1 {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    VisitsColumns(values: series.map { $0["views"].intValue }, height: 90, color: Brand.accent)
                    axis
                }
                .padding(.vertical, 4)
            } header: {
                Text(title)
            }
        }
    }
}

/// «Устройства»: iPhone / Android / сайт с телефона / сайт с компьютера, версии приложений и ОС.
struct VisitsDevicesBlock: View {
    let d: JSON

    private var platforms: [VisitsRow] {
        var out: [VisitsRow] = []
        for (i, r) in d["by_platform"].array.enumerated() {
            let u = Fmt.number(r["uniques"].intValue) + " уник."
            out.append(VisitsRow(id: i, title: VisitsFmt.platformTitle(r["platform"].stringValue),
                                 value: r["views"].intValue, extra: u))
        }
        return out
    }

    private var versions: [VisitsRow] {
        var out: [VisitsRow] = []
        for (i, r) in d["devices"]["app_versions"].array.enumerated() {
            let t = VisitsFmt.platformTitle(r["platform"].stringValue) + " " + r["version"].stringValue
            out.append(VisitsRow(id: i, title: t, value: r["uniques"].intValue, extra: nil))
        }
        return out
    }

    private var osVersions: [VisitsRow] {
        var out: [VisitsRow] = []
        for (i, r) in d["devices"]["os_versions"].array.enumerated() {
            let t = VisitsFmt.platformTitle(r["platform"].stringValue) + " " + r["os_version"].stringValue
            out.append(VisitsRow(id: i, title: t, value: r["uniques"].intValue, extra: nil))
        }
        return out
    }

    var body: some View {
        VisitsBarsBlock(title: "Устройства", rows: platforms,
                        footer: "Просмотры по платформам. Человек, заходивший с двух платформ, учтён в каждой.")
        VisitsBarsBlock(title: "Версии приложений", rows: versions, footer: "Уникальные посетители.")
        VisitsBarsBlock(title: "Версии ОС", rows: osVersions, footer: nil)
    }
}

/// «Откуда приходят».
struct VisitsSourcesBlock: View {
    let d: JSON

    private var rows: [VisitsRow] {
        var out: [VisitsRow] = []
        for (i, r) in d["by_source"].array.enumerated() {
            out.append(VisitsRow(id: i, title: VisitsFmt.sourceTitle(r["source"].stringValue),
                                 value: r["views"].intValue, extra: nil))
        }
        return out
    }

    private var footer: String {
        let n = d["raw_days"].int ?? 90
        return "Просмотры за последние " + String(n) + " дн."
    }

    var body: some View {
        VisitsBarsBlock(title: "Откуда приходят", rows: rows, footer: footer)
    }
}

/// «Когда смотрят»: по часам и тепловая карта день × час.
struct VisitsWhenBlock: View {
    let d: JSON

    private var hours: [Int] { VisitsFmt.hours(d["by_hour"]) }
    private var grid: [[Int]] { VisitsFmt.heatGrid(d["heatmap"]) }
    private var hasData: Bool { hours.contains(where: { $0 > 0 }) }

    private var footer: String {
        let n = d["hourly_days"].int ?? 30
        return "За последние " + String(n) + " дн., часы — по времени города заведения."
    }

    var body: some View {
        if hasData {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    VisitsColumns(values: hours, height: 70, color: Brand.blue)
                    VisitsHourAxis(leading: 0)
                }
                .padding(.vertical, 4)
                VisitsHeatmap(grid: grid)
                    .padding(.vertical, 4)
            } header: {
                Text("Когда смотрят")
            } footer: {
                Text(footer)
            }
        }
    }
}

/// «Посетители»: новые / вернувшиеся, вошедшие / гости, частота.
struct VisitsVisitorsBlock: View {
    let d: JSON

    var body: some View {
        if d["visitors"].isObject {
            Section {
                KVRow("Новые", Fmt.number(d["visitors"]["new"].intValue))
                KVRow("Вернувшиеся", Fmt.number(d["visitors"]["returning"].intValue))
                KVRow("Вошедшие в аккаунт", Fmt.number(d["visitors"]["logged_in"].intValue))
                KVRow("Гости", Fmt.number(d["visitors"]["guests"].intValue))
                KVRow("Заходили один раз", Fmt.number(d["visitors"]["frequency"]["once"].intValue))
                KVRow("Заходили 2–3 раза", Fmt.number(d["visitors"]["frequency"]["two_three"].intValue))
                KVRow("Заходили 4 и более раз", Fmt.number(d["visitors"]["frequency"]["four_plus"].intValue))
            } header: {
                Text("Посетители")
            }
        }
    }
}

// MARK: - Блоки, часть 2

struct VisitsBlocksB: View {
    let d: JSON
    let scopeShop: Bool
    let onPick: (VisitsShopRef) -> Void

    var body: some View {
        VisitsEngagementBlock(d: d)
        VisitsFunnelBlock(d: d)
        VisitsQueriesBlock(d: d)
        VisitsCampaignsBlock(d: d)
        VisitsModelsBlock(d: d)
        if !scopeShop {
            VisitsTopShopsBlock(d: d, onPick: onPick)
        }
        VisitsCitiesBlock(d: d)
        VisitsProductsBlock(d: d)
    }
}

/// «Вовлечённость»: среднее время, отказы, глубина.
struct VisitsEngagementBlock: View {
    let d: JSON

    var body: some View {
        if d["engagement"].isObject {
            Section {
                KVRow("Среднее время на странице", VisitsFmt.duration(d["engagement"]["avg_seconds"]))
                KVRow("Отказы (меньше 5 секунд)", VisitsFmt.pct(d["engagement"]["bounce_pct"]))
                KVRow("Глубина визита (карточек товаров)", VisitsFmt.decimal1(d["engagement"]["depth_avg"]))
                KVRow("Замерено визитов", Fmt.number(d["engagement"]["measured"].intValue))
            } header: {
                Text("Вовлечённость")
            }
        }
    }
}

/// «Путь к покупке»: просмотр → в корзину → оформление → заказ, с процентами; воронка по платформам.
struct VisitsFunnelBlock: View {
    let d: JSON

    private var steps: [VisitsRow] {
        let f = d["funnel"]
        return [
            VisitsRow(id: 0, title: "Просмотр", value: f["views"].intValue, extra: nil),
            VisitsRow(id: 1, title: "В корзину", value: f["carts"].intValue, extra: VisitsFmt.pct(f["cart_pct"])),
            VisitsRow(id: 2, title: "Оформление", value: f["checkouts"].intValue, extra: VisitsFmt.pct(f["checkout_pct"])),
            VisitsRow(id: 3, title: "Заказ", value: f["orders"].intValue, extra: VisitsFmt.pct(f["order_pct"])),
        ]
    }

    private var platformLines: [VisitsRow] {
        var out: [VisitsRow] = []
        for (i, r) in d["funnel_by_platform"].array.enumerated() {
            let checkouts = r["checkouts"].int.map { Fmt.number($0) } ?? "—"
            let v = Fmt.number(r["views"].intValue)
            let c = Fmt.number(r["carts"].intValue)
            let o = Fmt.number(r["orders"].intValue)
            let line = "\(v) → \(c) → \(checkouts) → \(o)"
            out.append(VisitsRow(id: i, title: VisitsFmt.platformTitle(r["platform"].stringValue),
                                 value: 0, extra: line))
        }
        return out
    }

    private var hasData: Bool { d["funnel"].isObject }

    var body: some View {
        if hasData {
            Section {
                ForEach(steps) { r in
                    VisitsBarRow(title: r.title, value: r.value, maxValue: steps[0].value, extra: r.extra)
                }
            } header: {
                Text("Путь к покупке")
            } footer: {
                Text("Процент — доля от предыдущего шага. Заказы — онлайн-заказы с сервера.")
            }
            if !platformLines.isEmpty {
                Section {
                    ForEach(platformLines) { r in
                        KVRow(r.title, r.extra)
                    }
                } header: {
                    Text("Путь к покупке по платформам")
                } footer: {
                    Text("Просмотр → корзина → оформление → заказ.")
                }
            }
        }
    }
}

/// «Поисковые запросы».
struct VisitsQueriesBlock: View {
    let d: JSON

    private var rows: [VisitsRow] {
        var out: [VisitsRow] = []
        for (i, r) in d["top_queries"].array.enumerated() {
            out.append(VisitsRow(id: i, title: r["query"].stringValue, value: r["views"].intValue, extra: nil))
        }
        return out
    }

    var body: some View {
        VisitsBarsBlock(title: "Поисковые запросы", rows: rows,
                        footer: "Запросы, с которых зашли на страницу (от 3 посетителей).")
    }
}

/// «Метки кампаний».
struct VisitsCampaignsBlock: View {
    let d: JSON

    private var rows: [VisitsRow] {
        var out: [VisitsRow] = []
        for (i, r) in d["campaigns"].array.enumerated() {
            let u = Fmt.number(r["uniques"].intValue) + " уник."
            out.append(VisitsRow(id: i, title: r["campaign"].stringValue, value: r["views"].intValue, extra: u))
        }
        return out
    }

    var body: some View {
        VisitsBarsBlock(title: "Метки кампаний", rows: rows, footer: nil)
    }
}

/// «Модели телефонов».
struct VisitsModelsBlock: View {
    let d: JSON

    private var rows: [VisitsRow] {
        var out: [VisitsRow] = []
        for (i, r) in d["devices"]["models"].array.enumerated() {
            out.append(VisitsRow(id: i, title: r["model"].stringValue, value: r["uniques"].intValue, extra: nil))
        }
        return out
    }

    var body: some View {
        VisitsBarsBlock(title: "Модели телефонов", rows: rows, footer: "Уникальные посетители, модели от 5 человек.")
    }
}

/// «Топ заведений» (только по площадке): нажатие открывает отчёт этого заведения.
struct VisitsTopShopsBlock: View {
    let d: JSON
    let onPick: (VisitsShopRef) -> Void

    private var shops: [JSON] { d["top_shops"].array }

    private func ref(_ j: JSON) -> VisitsShopRef? {
        guard let id = j["shop_id"].int else { return nil }
        return VisitsShopRef(id: id, name: j["name"].nonEmptyString ?? ("Заведение " + String(id)))
    }

    private func line(_ j: JSON) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(j["name"].nonEmptyString ?? "Без названия")
                    .font(.subheadline)
                    .foregroundColor(Brand.text)
                    .lineLimit(2)
                Text(Fmt.number(j["uniques"].intValue) + " уник.")
                    .font(.caption)
                    .foregroundColor(Brand.muted)
            }
            Spacer(minLength: 8)
            Text(Fmt.number(j["views"].intValue))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundColor(Brand.text)
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundColor(Brand.muted)
        }
    }

    var body: some View {
        if !shops.isEmpty {
            Section {
                ForEach(shops.indices, id: \.self) { i in
                    Button {
                        if let r = ref(shops[i]) { onPick(r) }
                    } label: {
                        line(shops[i])
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("Топ заведений")
            } footer: {
                Text("Просмотры страницы заведения. Нажмите, чтобы открыть отчёт по заведению.")
            }
        }
    }
}

/// «По городам».
struct VisitsCitiesBlock: View {
    let d: JSON

    private var rows: [VisitsRow] {
        var out: [VisitsRow] = []
        for (i, r) in d["by_city"].array.enumerated() {
            let u = Fmt.number(r["uniques"].intValue) + " уник."
            out.append(VisitsRow(id: i, title: r["name"].nonEmptyString ?? "Без города",
                                 value: r["views"].intValue, extra: u))
        }
        return out
    }

    var body: some View {
        VisitsBarsBlock(title: "По городам", rows: rows, footer: nil)
    }
}

/// «Товары»: самые просматриваемые карточки (с названием заведения), сортировка по выбору.
struct VisitsProductsBlock: View {
    let d: JSON
    @State private var sort: String = "views"

    private static let sorts: [PickerOption] = [
        PickerOption(value: "views", label: "Просмотры"),
        PickerOption(value: "uniques", label: "Уникальные"),
        PickerOption(value: "carts", label: "В корзину"),
        PickerOption(value: "orders", label: "Заказы"),
        PickerOption(value: "conversion_pct", label: "Конверсия"),
    ]

    private var items: [JSON] {
        let src = d["top_products"].array
        let key = sort
        return src.sorted { a, b in
            let x = a[key].double ?? -1
            let y = b[key].double ?? -1
            return x > y
        }
    }

    private func line(_ j: JSON) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(j["name"].nonEmptyString ?? "Без названия")
                .font(.subheadline)
                .foregroundColor(Brand.text)
                .lineLimit(2)
            if let s = j["shop_name"].nonEmptyString {
                Text(s)
                    .font(.caption)
                    .foregroundColor(Brand.muted)
            }
            Text(stats(j))
                .font(.caption)
                .foregroundColor(Brand.muted)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private func stats(_ j: JSON) -> String {
        var s = "Просмотры " + Fmt.number(j["views"].intValue)
        s += " · уник. " + Fmt.number(j["uniques"].intValue)
        s += " · в корзину " + Fmt.number(j["carts"].intValue)
        s += " · заказы " + Fmt.number(j["orders"].intValue)
        if let c = VisitsFmt.pct(j["conversion_pct"]) { s += " · " + c }
        return s
    }

    var body: some View {
        if !d["top_products"].array.isEmpty {
            Section {
                Picker("Сортировка", selection: $sort) {
                    ForEach(VisitsProductsBlock.sorts) { o in
                        Text(o.label).tag(o.value)
                    }
                }
                .pickerStyle(.menu)
                ForEach(items.indices, id: \.self) { i in
                    line(items[i])
                }
            } header: {
                Text("Товары")
            } footer: {
                Text("Не более 20 самых просматриваемых карточек за период.")
            }
        }
    }
}
