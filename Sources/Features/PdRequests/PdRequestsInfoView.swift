import SwiftUI

/// Текст последнего push pd_request («Запрос по персональным данным №N»): admin API для
/// запросов у сервера пока нет, поэтому экран-подсказка показывает то, что пришло в уведомлении.
/// Живёт только в памяти (не на диске): в тексте — вид запроса и срок ответа.
@MainActor
enum PdRequestsPushStore {
    struct Info {
        let id: Int?
        let title: String
        let body: String
    }

    private(set) static var last: Info?

    /// Запомнить заголовок и текст из aps.alert серверного push.
    static func remember(id: Int?, userInfo: [AnyHashable: Any]) {
        var title = ""
        var body = ""
        if let aps = userInfo["aps"] as? [String: Any] {
            if let alert = aps["alert"] as? [String: Any] {
                title = (alert["title"] as? String) ?? ""
                body = (alert["body"] as? String) ?? ""
            } else if let s = aps["alert"] as? String {
                body = s
            }
        }
        last = Info(id: id, title: title, body: body)
    }

    /// Выход из аккаунта — текст прежнего сеанса не показываем.
    static func clear() { last = nil }
}

/// Раздел «Персональные данные»: куда вести запрос гражданина по 152-ФЗ (push pd_request).
///
/// У сервера нет admin API для таблицы pd_requests (список, карточка, ответ) и нет страницы
/// в админке сайта, поэтому здесь — пояснение, текст уведомления, просмотр таблицы
/// pd_requests в разделе «База данных» и ссылка на сайт.
struct PdRequestsInfoView: View {
    let openId: Int?

    init(openId: Int? = nil) {
        self.openId = openId
    }

    /// Текст push — только если он про этот запрос (или номер не передан).
    private var push: PdRequestsPushStore.Info? {
        guard let p = PdRequestsPushStore.last else { return nil }
        if let id = openId, let pid = p.id, id != pid { return nil }
        return p
    }

    private var siteURL: URL {
        API.baseURL.appendingPathComponent("admin/database.php")
    }

    var body: some View {
        List {
            if let id = openId {
                Section {
                    if let p = push, !p.title.isEmpty {
                        Text(p.title)
                            .font(.headline)
                    } else {
                        Text("Запрос по персональным данным №" + String(id))
                            .font(.headline)
                    }
                    if let p = push, !p.body.isEmpty {
                        Text(p.body)
                            .font(.subheadline)
                    }
                } header: {
                    Text("Из уведомления")
                }
            }
            Section {
                Text("Человек воспользовался правом по закону о персональных данных (152-ФЗ): узнать, какие данные о нём хранятся, исправить или удалить их, отозвать согласие. Ответить нужно в течение 10 рабочих дней — срок указан в уведомлении.")
                    .font(.subheadline)
            } header: {
                Text("Что это")
            }
            Section {
                NavigationLink(destination: DatabaseTableView(name: "pd_requests", has2FA: true)) {
                    Label("Посмотреть запросы (таблица pd_requests)", systemImage: "tablecells")
                }
                Link(destination: siteURL) {
                    Label("Открыть админку сайта", systemImage: "safari")
                }
            } header: {
                Text("Где обработать")
            } footer: {
                Text("Отдельного раздела для таких запросов в приложении пока нет: в таблице видны номер, вид запроса, текст человека и срок ответа. Ответ и исполнение — на сайте. Раздел появится, когда сервер даст для него API.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(AdminSection.pdRequests.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
