import SwiftUI

/// Корень: экран блокировки → вход → главные вкладки.
struct RootView: View {
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var lock: AppLock
    @EnvironmentObject private var notifier: Notifier
    @Environment(\.scenePhase) private var scenePhase
    /// Заслонка и блокировка в своём окне поверх листов и алертов (SecurityOverlay).
    @ObservedObject private var securityOverlay = SecurityOverlay.shared

    var body: some View {
        ZStack {
            if session.isLoggedIn {
                MainTabView()
            } else {
                LoginView()
            }
            overlay
            CopiedToastHost()
        }
        .animation(.easeInOut(duration: 0.2), value: lock.isLocked)
        .animation(.easeInOut(duration: 0.2), value: session.isLoggedIn)
        .onAppear { syncSecurityOverlay() }
        .onChange(of: lock.isLocked) { _ in syncSecurityOverlay() }
        .onChange(of: session.isLoggedIn) { _ in syncSecurityOverlay() }
        // Новое значение берём из аргумента: внутри onChange(of:perform:) свойство scenePhase ещё СТАРОЕ —
        // из-за этого заслонка показывалась на активном приложении и пропадала в переключателе.
        .onChange(of: scenePhase) { phase in syncSecurityOverlay(phase: phase) }
        // id — блок отрабатывает заново после входа и после выхода.
        .task(id: session.isLoggedIn) {
            if session.isLoggedIn {
                notifier.start()
                await AdminPush.registerIfPossible()
            } else {
                notifier.stop()
            }
        }
    }

    /// Окно заслонки/блокировки — по входу, блокировке и активности сцены.
    private func syncSecurityOverlay() { syncSecurityOverlay(phase: scenePhase) }

    private func syncSecurityOverlay(phase: ScenePhase) {
        securityOverlay.update(locked: session.isLoggedIn && lock.isLocked, inactive: phase != .active)
    }

    /// Запасной путь: окно не создалось (нет сцены) — заслонка и блокировка в ZStack, как раньше
    /// (листы они тогда не закрывают). Обычно всё рисует окно SecurityOverlay.
    @ViewBuilder
    private var overlay: some View {
        if securityOverlay.usingWindow {
            EmptyView()
        } else if session.isLoggedIn && lock.isLocked {
            LockView()
                .transition(.opacity)
        } else if scenePhase != .active {
            // В переключателе приложений не показываем данные площадки (и при выключенной блокировке: ПДн всех пользователей).
            // Круг А №11: и на экране входа — при первой привязке 2FA там открыт ключ TOTP, а человек как раз
            // уходит в приложение-аутентификатор; снимок с ключом остался бы в переключателе и кэше снимков iOS.
            PrivacyCover()
        }
    }
}

/// Заслонка для переключателя приложений.
struct PrivacyCover: View {
    var body: some View {
        ZStack {
            Brand.bg.ignoresSafeArea()
            VStack(spacing: 10) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 44))
                    .foregroundColor(Brand.accent)
                Text("Yumurta Admin")
                    .font(.headline)
            }
        }
    }
}

/// Экран блокировки: Face ID / код-пароль телефона.
struct LockView: View {
    @EnvironmentObject private var lock: AppLock
    @EnvironmentObject private var session: Session
    @State private var askSignOut = false

    var body: some View {
        ZStack {
            Brand.bg.ignoresSafeArea()
            VStack(spacing: 18) {
                Spacer()
                Image(systemName: "lock.shield")
                    .font(.system(size: 56))
                    .foregroundColor(Brand.accent)
                Text("Админ-панель заблокирована")
                    .font(.title3.weight(.semibold))
                Text(session.userName)
                    .foregroundColor(Brand.muted)
                if let e = lock.lastError {
                    Text(e)
                        .font(.footnote)
                        .foregroundColor(Brand.redText)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
                Button {
                    Task { await lock.unlock() }
                } label: {
                    Label("Открыть — " + lock.methodName, systemImage: "faceid")
                        .frame(maxWidth: 280)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                Spacer()
                Button("Выйти из аккаунта") { askSignOut = true }
                    .font(.footnote)
                    .padding(.bottom, 24)
            }
        }
        .task { await lock.unlock() }
        .confirmationDialog("Выйти из аккаунта?", isPresented: $askSignOut, titleVisibility: .visible) {
            Button("Выйти", role: .destructive) {
                Task {
                    await session.signOut()
                    lock.didLogin()
                }
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Потом нужно будет снова ввести e-mail и пароль.")
        }
    }
}
