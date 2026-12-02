import SwiftUI

/// «Yumurta Admin» — админ-панель площадки yumurta.ru на телефоне.
@main
struct YumurtaAdminApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var session = Session.shared
    @StateObject private var router = AppRouter.shared
    @StateObject private var notifier = Notifier.shared
    @StateObject private var lock = AppLock.shared
    @Environment(\.scenePhase) private var scenePhase
    /// Волна 37: когда свернули приложение (для «долгого перерыва»).
    @State private var backgroundedAt: Date?
    /// Дольше этого перерыва открытые экраны перечитываются при возврате.
    private static let staleAfter: TimeInterval = 300

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(session)
                .environmentObject(router)
                .environmentObject(notifier)
                .environmentObject(lock)
                .tint(Brand.accent)
                .onOpenURL { url in router.handle(url: url) }
        }
        .onChange(of: scenePhase) { phase in
            handle(phase)
        }
    }

    /// Волна 37: после долгого фона (или перевода часов назад) перечитать открытые экраны и
    /// заново отправить push-токен (его могли сменить/сбросить за время перерыва).
    @MainActor
    private func returnedFromBackground() {
        guard let since = backgroundedAt else { return }
        backgroundedAt = nil
        guard session.isLoggedIn else { return }
        let away = Date().timeIntervalSince(since)
        guard away >= Self.staleAfter || away < 0 else { return }
        NotificationCenter.default.post(name: .adminReturnedAfterLongAway, object: nil)
        Task { await AdminPush.registerIfPossible() }
    }

    @MainActor
    private func handle(_ phase: ScenePhase) {
        switch phase {
        case .active:
            lock.appDidBecomeActive()
            Task { await notifier.refreshAuthorization() }
            Task { await AdminPush.retryPendingUnbind() }
            if session.isLoggedIn { notifier.start() }
            returnedFromBackground()
        case .background:
            backgroundedAt = Date()
            lock.appDidEnterBackground()
            notifier.stop()
            if session.isLoggedIn { Notifier.scheduleBackgroundRefresh() }
        default:
            break
        }
    }
}
