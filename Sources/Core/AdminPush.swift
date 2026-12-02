import Foundation
import UIKit
import UserNotifications

/// Серверные push для приложения администратора.
///
/// ВКЛЮЧЕНО (волна А72, ответ сервера на П-29.1): /api/v1/push/register принимает
/// платформу 'ios_admin', push администратору уходят в APNs с топиком
/// ru.marketplace.admin. Типы и данные push — AppRouter.sectionForPushType.
///
/// История (как было до А72): /api/v1/push/register принимает платформы только
/// web / android / ios / ios_seller, а любое другое значение молча записывает
/// как 'android' (FCM) — токен APNs ушёл бы не туда, и push не дошёл бы.
/// Платформа 'ios' тоже не годится: у неё apns-topic клиентского приложения
/// (ru.marketplace.client.premium), а у админа свой — ru.marketplace.admin.
///
/// Что было нужно на сервере (заявка П-29, сделано в А72):
///   1. 'ios_admin' в списке $allowed в /api/v1/push/register (routes/api_v1.php);
///   2. в core/Push.php::toUser — ветка для 'ios_admin': APNs с
///      apns-topic = ru.marketplace.admin (как сделано для ios_seller через
///      topicSeller()); значение enum push_tokens.platform сервер расширит сам
///      (Push::ensurePlatform), миграция не обязательна;
///   3. (по желанию) больше событий для админов через notifyAdmins(): новая
///      заявка магазина, обращение в поддержку, жалоба, возврат и т.д.
/// Локальные уведомления по опросу очередей (Notifier) работают и дальше —
/// они же подстраховывают, если push не дошёл.
enum AdminPush {
    /// Поддерживает ли сервер платформу ios_admin. Сервер её принимает с волны А72 (П-29.1),
    /// поэтому токен регистрируется — строго с platform = "ios_admin" (см. registerIfPossible).
    static let serverSupportsAdminPlatform = true

    /// Значение поля platform для /api/v1/push/register.
    static let platform = "ios_admin"

    private static let tokenKey = "admin.push.deviceToken"
    private static let registeredKey = "admin.push.registered"

    /// Сервер подтвердил токен ЭТОГО телефона (ответ /push/register: registered = true).
    /// Тогда о категориях, которые сервер присылает push'ем (NotifyCategory.serverPushed),
    /// Notifier не показывает свои локальные баннеры — иначе одно событие пришло бы дважды.
    static var serverPushRegistered: Bool {
        UserDefaults.standard.bool(forKey: registeredKey)
    }

    /// Забыть подтверждение (выход, истёкшая сессия, новый токен).
    static func forgetRegistration() {
        UserDefaults.standard.removeObject(forKey: registeredKey)
    }

    /// Последний device-токен APNs (hex) или nil.
    static var deviceToken: String? {
        UserDefaults.standard.string(forKey: tokenKey)
    }

    /// Сохранить токен из didRegisterForRemoteNotificationsWithDeviceToken.
    static func setDeviceToken(_ data: Data) {
        let hex = data.map { String(format: "%02x", $0) }.joined()
        // Новый токен сервер ещё не подтвердил — до ответа /push/register локальные баннеры нужны.
        if hex != deviceToken { forgetRegistration() }
        UserDefaults.standard.set(hex, forKey: tokenKey)
    }

    // ── Получатель push и отложенная отвязка ──────────────────────────────────
    private static let lastUserKey = "admin.push.lastUser"

    /// Запомнить id вошедшего (для сверки user_id получателя в push).
    static func rememberUser(_ id: Int?) {
        if let i = id, i > 0 { UserDefaults.standard.set(i, forKey: lastUserKey) }
    }

    /// Явный выход: id забываем — любой push с user_id после этого чужой.
    static func forgetUser() {
        UserDefaults.standard.removeObject(forKey: lastUserKey)
    }

    private static func intValue(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String { return Int(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    /// Push не для вошедшего: после выхода (приложение ничего не показывает и не открывает) или
    /// user_id получателя не совпадает с вошедшим. Нет user_id (локальное уведомление, старый
    /// сервер) при входе — не чужой. Сессия кончилась сама (id помним) — свои push показываем.
    @MainActor
    static func isForeign(_ userInfo: [AnyHashable: Any]) -> Bool {
        // Id вошедшего: запомненный при входе, а у вошедших до этой версии — из профиля сессии.
        let stored = UserDefaults.standard.integer(forKey: lastUserKey)
        let me = stored > 0 ? stored : (Session.shared.user["id"].int ?? 0)
        let uid = intValue(userInfo["user_id"]) ?? 0
        if !Session.shared.isLoggedIn { return uid <= 0 || me == 0 || me != uid }
        return uid > 0 && me > 0 && me != uid
    }

    /// Выход без ответа сервера: запоминаем push-токен в Keychain и досылаем отвязку.
    static func markPendingUnbind() {
        guard let t = deviceToken, !t.isEmpty else { return }
        Keychain.set(t, for: .pendingUnbind)
    }

    /// Вошли (в том числе тот же человек) — отвязывать токен не нужно.
    static func clearPendingUnbind() {
        Keychain.delete(.pendingUnbind)
    }

    /// Дослать отвязку, пока никто не вошёл. POST push/unregister без Authorization;
    /// 2xx или 404 (старый сервер) — готово, иначе повторим при следующем запуске или возврате в приложение.
    @MainActor
    static func retryPendingUnbind() async {
        guard !Session.shared.isLoggedIn, let t = Keychain.get(.pendingUnbind) else { return }
        unbindInBackground(t)
    }

    /// Единственный идущий запрос отвязки: сервер гасит токен, не проверяя владельца, поэтому
    /// регистрация токена нового входа (registerIfPossible) ждёт его окончания.
    @MainActor
    private static var pendingUnbindTask: Task<Void, Never>?

    /// Отправить отвязку токена; одновременно идёт только один запрос.
    @MainActor
    static func unbindInBackground(_ t: String) {
        guard pendingUnbindTask == nil else { return }
        pendingUnbindTask = Task { @MainActor in
            defer { pendingUnbindTask = nil }
            do {
                _ = try await API.shared.request("POST", "/api/v1/push/unregister", body: ["token": t], auth: false, timeout: 15)
                finishUnbind(t)
            } catch {
                if let e = error as? APIError, e.status == 404 {
                    finishUnbind(t)
                } else if !Session.shared.isLoggedIn {
                    markPendingUnbind()   // не дошло — повторим при старте/возврате в приложение
                }
            }
        }
    }

    @MainActor
    private static func finishUnbind(_ token: String) {
        // Пока шёл запрос, могли войти (запись сброшена) или выйти с другим токеном — чужое не трогаем.
        if Keychain.get(.pendingUnbind) == token { Keychain.delete(.pendingUnbind) }
    }

    /// Попросить у iOS токен APNs, если уведомления разрешены (токен нужен на будущее).
    @MainActor
    static func registerForRemoteIfAuthorized() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        let ok = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
        if ok { UIApplication.shared.registerForRemoteNotifications() }
    }

    /// Отправить токен на сервер — ТОЛЬКО если сервер знает платформу ios_admin.
    /// POST /api/v1/push/register {token, platform: "ios_admin", app_version?, app_build?,
    /// device_id?, device_model?, os_version?} — поля установки (волна А105,
    /// AppInstalls::fromPush) как у других приложений: без них приложение администратора
    /// в «Приложениях» сайта видно без версии и модели. Старый сервер их игнорирует.
    @MainActor
    static func registerIfPossible() async {
        guard serverSupportsAdminPlatform else { return }
        guard Session.shared.isLoggedIn, let token = deviceToken else { return }
        // Идущая отвязка прежнего входа должна закончиться раньше регистрации, иначе погасит и новый токен.
        await pendingUnbindTask?.value
        guard Session.shared.isLoggedIn else { return }
        var body: [String: Any?] = ["token": token, "platform": platform]
        // Новый id установки — только когда файлы телефона открыты (после первой разблокировки).
        let extra = InstallInfo.pushFields(canCreate: UIApplication.shared.isProtectedDataAvailable)
        for (k, v) in extra { body[k] = v }
        // Ответ: {registered: bool, reassigned: bool} (routes/api_v1.php). Ошибка сети —
        // прежнее значение не трогаем: при следующем запуске регистрация повторится.
        guard let d = try? await API.shared.post("/api/v1/push/register", body: body) else { return }
        let ok = d["registered"].bool ?? true
        UserDefaults.standard.set(ok, forKey: registeredKey)
    }
}
