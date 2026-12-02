import UIKit
import UserNotifications

/// Уведомления и фоновые задачи.
///
/// * Локальные уведомления Notifier (рост очередей) показываются и при открытом
///   приложении; тап открывает раздел (userInfo["section"]).
/// * Токен APNs запрашивается, если уведомления разрешены, и хранится локально.
///   На сервер он уходит ТОЛЬКО когда `AdminPush.serverSupportsAdminPlatform == true`
///   (сегодня сервер не знает платформу ios_admin — см. AdminPush.swift).
/// * Фоновая проверка очередей — BGAppRefreshTask (регистрируется здесь, до конца запуска).
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        InstallMark.checkOnce()   // новая установка после удаления: токены Keychain прежнего человека стираются
        Task { @MainActor in await AdminPush.retryPendingUnbind() }   // выход был без сети — досылаем отвязку push-токена
        Notifier.registerBackgroundTask()
        NumericKeyboardDone.install()
        Task { @MainActor in
            await Notifier.shared.refreshAuthorization()
            await AdminPush.registerForRemoteIfAuthorized()
        }
        // Холодный старт по тапу на уведомление: iOS сама вызовет
        // userNotificationCenter(_:didReceive:) — делегат назначен выше, до конца запуска.
        // launchOptions[.remoteNotification] не разбираем: тап открывал раздел дважды.
        return true
    }

    /// Токен APNs получен: сохраняем; на сервер — только если он знает ios_admin.
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        AdminPush.setDeviceToken(deviceToken)
        Task { @MainActor in await AdminPush.registerIfPossible() }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // Без токена работают локальные уведомления по опросу — ничего не делаем.
    }

    /// Уведомление при открытом приложении: показываем, если категория не выключена.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let info = notification.request.content.userInfo
        let raw = info["category"] as? String
        let type = info["type"] as? String
        let shopRaw = info["shop_id"]
        let shopId: Int? = (shopRaw as? Int) ?? (shopRaw as? String).flatMap { Int($0) }
        // Категория: у локального — ключ category, у серверного push — по type.
        // Выключенная в настройках категория не показывает баннер при открытом приложении.
        let category: NotifyCategory = raw.flatMap { NotifyCategory(rawValue: $0) } ?? NotifyCategory.forPushType(type ?? "")
        Task { @MainActor in
            // Никто не вошёл или push адресован другому человеку (токен остался от прежнего входа) — без баннера.
            if !Session.shared.isLoggedIn || AdminPush.isForeign(info) {
                completionHandler([])
                return
            }
            if !Notifier.shared.isEnabled(category) {
                completionHandler([])
                return
            }
            // Сообщение организации, чей чат сейчас на экране: баннер не нужен —
            // просим чат подтянуть новое сразу, не дожидаясь опроса раз в 15 с.
            if type == "shop_support", let sid = shopId, sid == ShopSupportLive.visibleShopId {
                NotificationCenter.default.post(name: ShopSupportLive.poke, object: nil)
                completionHandler([])
                return
            }
            // Новое сообщение в обращении, которое открыто на экране: перечитать, без баннера.
            let ticketRaw = info["id"]
            let ticketId: Int? = (ticketRaw as? Int) ?? (ticketRaw as? String).flatMap { Int($0) }
            if type == "support_ticket", let tid = ticketId, tid == SupportTicketLive.visibleId {
                NotificationCenter.default.post(name: SupportTicketLive.poke, object: nil)
                completionHandler([])
                return
            }
            // Новое обращение: сервер уже сообщил — рост счётчика «Поддержки» второй раз локально не объявлять.
            if type == "support_ticket" {
                Notifier.shared.absorbServerPush(.support, id: notification.request.identifier)
            }
            completionHandler([.banner, .list, .sound])
        }
    }

    /// Тап по уведомлению → раздел.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        Task { @MainActor in
            // Чужой push (другой получатель / после выхода) ничего не открывает.
            if !AdminPush.isForeign(info) {
                if (info["type"] as? String) == "support_ticket" {
                    Notifier.shared.absorbServerPush(.support, id: response.notification.request.identifier)
                }
                AppRouter.shared.handleNotification(userInfo: info)
            }
            completionHandler()
        }
    }

    /// Тихий push (когда сервер начнёт их слать): обновить счётчики.
    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        // refresh(force:) — 5–9 запросов, у фонового push ~30 с: гонка с таймером 25 с,
        // completionHandler — ровно один раз, проигравшая задача отменяется.
        Task { @MainActor in
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await Notifier.shared.refresh(force: true) }
                group.addTask { _ = try? await Task.sleep(nanoseconds: 25_000_000_000) }
                _ = await group.next()
                // Ответ системе — сразу по первому результату: группа ещё ждёт отменённую задачу,
                // а она может не отреагировать на отмену вовремя.
                completionHandler(.newData)
                group.cancelAll()
            }
        }
    }
}

/// Цифровые клавиатуры iOS (numberPad/decimalPad/phonePad) без клавиши «Return» — закрыть их нечем.
/// Один раз на всё приложение: при начале ввода в такое поле добавляем над клавиатурой кнопку «Готово».
/// Поля с уже заданной своей панелью не трогаем; вид остальных клавиатур не меняется.
enum NumericKeyboardDone {
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        NotificationCenter.default.addObserver(forName: UITextField.textDidBeginEditingNotification,
                                               object: nil, queue: .main) { note in
            guard let field = note.object as? UITextField, field.inputAccessoryView == nil else { return }
            switch field.keyboardType {
            case .numberPad, .decimalPad, .phonePad, .asciiCapableNumberPad:
                let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
                bar.items = [
                    UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
                    UIBarButtonItem(title: "Готово", style: .done, target: field, action: #selector(UIResponder.resignFirstResponder))
                ]
                bar.sizeToFit()
                field.inputAccessoryView = bar
                field.reloadInputViews()
            default:
                break
            }
        }
    }
}
