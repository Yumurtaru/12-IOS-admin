import Foundation
import Security
import UIKit

/// Хранение секретов в Keychain (не в UserDefaults): токены админа — ключи от всей площадки.
enum Keychain {
    /// Ключи записей.
    enum Key: String {
        case accessToken = "ru.marketplace.admin.access_token"
        case refreshToken = "ru.marketplace.admin.refresh_token"
        /// Push-токен, который надо отвязать от аккаунта после выхода без сети (в clearAll не входит).
        case pendingUnbind = "ru.marketplace.admin.push_unbind_pending"
    }

    /// Записать строку (старое значение заменяется). true — успех.
    @discardableResult
    static func set(_ value: String, for key: Key) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key.rawValue,
        ]
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecValueData as String] = data
        // «После первой разблокировки, только это устройство»: фоновая проверка
        // очередей (BGAppRefreshTask) читает токен при заблокированном экране,
        // а в резервную копию на другой телефон токен не попадает.
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess
    }

    /// Прочитать строку или nil.
    static func get(_ key: Key) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        guard let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
        return text
    }

    /// Удалить запись.
    static func delete(_ key: Key) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key.rawValue,
        ]
        SecItemDelete(query as CFDictionary)
    }

    /// Стереть все токены.
    static func clearAll() {
        delete(.accessToken)
        delete(.refreshToken)
    }
}

/// Потокобезопасный доступ к токенам: API читает их с любого потока,
/// Session пишет с главного. Значения кэшируются в памяти, источник — Keychain.
final class TokenStore {
    /// Единственный экземпляр.
    static let shared = TokenStore()

    private let lock = NSLock()
    private var access: String?
    private var refresh: String?
    private var loaded = false
    /// Эпоха сессии: растёт при каждом выходе (clear). Продление токена, начатое в прежней эпохе,
    /// ничего не записывает — иначе после «Выйти» оно вернуло бы access-токен в Keychain.
    private var _epoch = 0

    private init() {}

    var epoch: Int {
        lock.lock(); defer { lock.unlock() }
        return _epoch
    }

    /// Записать токен, только если эпоха не сменилась с начала продления. false — был выход, ничего не записано.
    @discardableResult
    func save(access newAccess: String, ifEpoch e: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard e == _epoch else { return false }
        loaded = true
        access = newAccess
        Keychain.set(newAccess, for: .accessToken)
        return true
    }

    private func loadIfNeeded() {
        if loaded { return }
        // До первого чтения токенов: новая установка — стереть то, что пережило удаление приложения;
        // вошедшие раньше: refresh из cookie на диске — в Keychain, cookie удалить.
        InstallMark.checkOnce()
        if Keychain.get(.refreshToken) == nil, let rt = API.cookieValue("refresh_token") {
            Keychain.set(rt, for: .refreshToken)
        }
        API.deleteCookie("refresh_token")
        access = Keychain.get(.accessToken)
        refresh = Keychain.get(.refreshToken)
        loaded = true
    }

    /// Текущий access-токен (JWT) или nil.
    var accessToken: String? {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return access
    }

    /// Текущий refresh-токен или nil.
    var refreshToken: String? {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return refresh
    }

    /// Сохранить пару токенов. refresh = nil — оставить прежний.
    func save(access newAccess: String, refresh newRefresh: String?) {
        lock.lock(); defer { lock.unlock() }
        loaded = true
        access = newAccess
        Keychain.set(newAccess, for: .accessToken)
        if let r = newRefresh, !r.isEmpty {
            refresh = r
            Keychain.set(r, for: .refreshToken)
        }
    }

    /// Стереть токены (выход).
    func clear() {
        lock.lock(); defer { lock.unlock() }
        loaded = true
        _epoch += 1
        access = nil
        refresh = nil
        Keychain.clearAll()
    }
}

/// Первый запуск после установки. Keychain переживает удаление приложения (UserDefaults и Application Support — нет):
/// после переустановки открывался вход прежнего человека. Метки нет и нет признаков прежней версии
/// (ключи UserDefaults сессии и блокировки, файл номера установки) — новая установка: токены стираются, ставится метка.
/// Есть признак — обновление: вход сохраняется, метка ставится.
enum InstallMark {
    static let key = "admin.installed"
    /// Ключи UserDefaults прежних версий.
    static let priorKeys: Set<String> = ["admin.session.user", "admin.lock.enabled", "admin.session.lastEmail"]

    /// true — новая установка: стереть Keychain.
    static func isFreshInstall(marked: Bool, defaultsKeys: [String], installFileExists: Bool) -> Bool {
        if marked || installFileExists { return false }
        return !defaultsKeys.contains { priorKeys.contains($0) }
    }

    private static var done = false

    /// Один раз за запуск, только на главном потоке и при доступных данных (до первой разблокировки UserDefaults закрыт
    /// и выглядит пустым - вошедшего стёрло бы по ошибке; тогда проверка повторится позже).
    static func checkOnce() {
        guard !done, Thread.isMainThread, UIApplication.shared.isProtectedDataAvailable else { return }
        done = true
        run(wipe: { Keychain.clearAll() })
    }

    /// Проверить один раз за запуск: новая установка — wipe(), затем метка.
    static func run(defaults: UserDefaults = .standard, wipe: () -> Void) {
        if defaults.bool(forKey: key) { return }
        let fileExists = InstallInfo.fileURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        if isFreshInstall(marked: false, defaultsKeys: Array(defaults.dictionaryRepresentation().keys), installFileExists: fileExists) {
            wipe()
        }
        defaults.set(true, forKey: key)
    }
}
