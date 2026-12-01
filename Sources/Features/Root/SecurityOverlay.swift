import SwiftUI
import UIKit

/// Заслонка переключателя приложений и экран блокировки — в ОТДЕЛЬНОМ окне поверх всего.
///
/// Раньше PrivacyCover и LockView лежали в ZStack корня, а `.sheet` iOS показывает поверх
/// корневого контроллера: открытый лист (пароль владельца в ShopOwnerPasswordSheet, новая
/// организация, корректировка кошелька) оставался в снимке переключателя и работал поверх
/// LockView после 5 минут в фоне без Face ID. Стандартный приём — своё UIWindow с уровнем
/// выше алертов на сцене приложения: оно закрывает и листы, и алерты, а введённое в листах
/// не теряется (лист не закрывается, он просто под окном).
///
/// Окно создаётся один раз и прячется (`isHidden`), когда закрывать нечего. Если сцены нет
/// (не должно быть), `usingWindow == false`, и RootView показывает заслонку по-старому в ZStack.
@MainActor
final class SecurityOverlay: ObservableObject {
    /// Единственный экземпляр.
    static let shared = SecurityOverlay()

    /// Показан экран блокировки (Face ID / код).
    @Published private(set) var showLock = false
    /// Показана заслонка (приложение не активно: переключатель, снимок iOS).
    @Published private(set) var showCover = false
    /// Окно создано — заслонку и блокировку рисует оно, а не ZStack корня.
    @Published private(set) var usingWindow = false

    private var window: UIWindow?
    private weak var previousKey: UIWindow?
    /// Последнее «приложение не активно» — для отложенной проверки перед тем, как спрятать окно.
    private var lastInactive = false

    private init() {}

    /// Привести окно к состоянию: заблокировано (вошли и isLocked) и/или сцена не активна.
    func update(locked: Bool, inactive: Bool) {
        lastInactive = inactive
        if locked || inactive {
            apply(locked: locked, inactive: inactive)
            return
        }
        // Прячем на следующем витке: при возврате из фона scenePhase = .active может прийти
        // раньше, чем AppLock поставит isLocked — иначе на кадр мелькнули бы данные.
        Task { @MainActor [weak self] in
            guard let self else { return }
            let lockedNow = Session.shared.isLoggedIn && AppLock.shared.isLocked
            self.apply(locked: lockedNow, inactive: self.lastInactive)
        }
    }

    private func apply(locked: Bool, inactive: Bool) {
        if locked && !showLock {
            // Клавиатура живёт в своём окне выше нашего — убираем её (текст в полях остаётся).
            _ = UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        showLock = locked
        showCover = !locked && inactive
        if locked || inactive {
            present(makeKey: locked)
        } else {
            hide()
        }
    }

    private func present(makeKey: Bool) {
        if window == nil { window = makeWindow() }
        guard let w = window else {
            usingWindow = false
            return
        }
        usingWindow = true
        if w.isHidden {
            previousKey = w.windowScene?.windows.first(where: { $0.isKeyWindow && $0 !== w })
            w.isHidden = false
        }
        if makeKey && !w.isKeyWindow { w.makeKey() }
    }

    private func hide() {
        guard let w = window, !w.isHidden else { return }
        if w.isKeyWindow { previousKey?.makeKey() }
        w.isHidden = true
        previousKey = nil
    }

    private func makeWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else {
            return nil
        }
        let w = UIWindow(windowScene: scene)
        w.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 1)
        w.backgroundColor = .clear
        let content = SecurityOverlayContent()
            .environmentObject(self)
            .environmentObject(AppLock.shared)
            .environmentObject(Session.shared)
            .tint(Brand.accent)
        let host = UIHostingController(rootView: AnyView(content))
        host.view.backgroundColor = .clear
        // VoiceOver не уходит в окно приложения под заслонкой.
        host.view.accessibilityViewIsModal = true
        w.rootViewController = host
        w.isHidden = true
        return w
    }
}

/// Содержимое окна заслонки: блокировка важнее заслонки (как раньше в RootView).
struct SecurityOverlayContent: View {
    @EnvironmentObject private var overlay: SecurityOverlay

    var body: some View {
        ZStack {
            if overlay.showLock {
                LockView()
                    .transition(.opacity)
            } else if overlay.showCover {
                PrivacyCover()
            }
        }
        .animation(.easeInOut(duration: 0.2), value: overlay.showLock)
    }
}
