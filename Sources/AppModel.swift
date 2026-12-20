import Foundation
import Combine

/// Tiny forwarding box so model callbacks can be wired after `init` completes.
final class CallbackRelay<T> {
    var handler: ((T) -> Void)?
    func send(_ value: T) { handler?(value) }
}

/// UI-facing state. Owns the two guards and bridges their callbacks to the
/// main thread.
final class AppModel: ObservableObject {
    @Published private(set) var wallpaper: WallpaperSnapshot
    @Published private(set) var soundBridge: SoundBridgeObservation?
    @Published private(set) var autoWallpaper: Bool
    @Published private(set) var loginItemEnabled: Bool
    @Published private(set) var loginItemMessage: String?

    let safeMode: Bool
    private let settings: Settings
    private let loginItem: LoginItemManager
    private let wallpaperGuard: WallpaperGuard
    private let bridgeEngine: RecoveryEngine
    private let wallpaperLogger: FileLogger
    private let bridgeLogger: FileLogger
    private let wallpaperRelay = CallbackRelay<WallpaperSnapshot>()
    private let bridgeRelay = CallbackRelay<SoundBridgeObservation>()

    init(settings: Settings = .shared) {
        self.settings = settings
        self.safeMode = settings.noAutoOverride
        self.autoWallpaper = settings.effectiveAutoWallpaper
        self.loginItem = LoginItemManager()
        self.loginItemEnabled = loginItem.isEnabled

        let wallpaperLogger = FileLogger(url: AppPaths.wallpaperLog)
        let bridgeLogger = FileLogger(url: AppPaths.soundBridgeLog)
        self.wallpaperLogger = wallpaperLogger
        self.bridgeLogger = bridgeLogger
        self.wallpaper = WallpaperSnapshot(autoEnabled: settings.effectiveAutoWallpaper)

        let relay = wallpaperRelay
        self.wallpaperGuard = WallpaperGuard(logger: wallpaperLogger) { snapshot in
            relay.send(snapshot)
        }
        let bridgeRelay = self.bridgeRelay
        let env = RealSoundBridgeEnvironment(logger: bridgeLogger)
        self.bridgeEngine = RecoveryEngine(env: env, logger: bridgeLogger) { observation in
            bridgeRelay.send(observation)
        }

        wallpaperRelay.handler = { [weak self] snapshot in
            DispatchQueue.main.async { self?.wallpaper = snapshot }
        }
        bridgeRelay.handler = { [weak self] observation in
            DispatchQueue.main.async { self?.soundBridge = observation }
        }
    }

    func start() {
        wallpaperGuard.start(autoEnabled: settings.effectiveAutoWallpaper)
        // Single status read at launch; after that SoundBridge is only probed
        // when the popover opens or the user clicks 恢复.
        bridgeEngine.refreshNow()
    }

    // MARK: - Toggles

    func setAutoWallpaper(_ enabled: Bool) {
        guard !safeMode else { return }
        settings.autoWallpaper = enabled
        autoWallpaper = enabled
        wallpaperGuard.setAutoEnabled(enabled)
    }

    /// Called when the popover opens so the SoundBridge card is fresh.
    func refreshSoundBridge() {
        bridgeEngine.refreshNow()
    }

    // MARK: - Manual recovery

    func restoreWallpaper() {
        wallpaperGuard.triggerManual()
    }

    func restoreSoundBridge() {
        bridgeEngine.runManual()
    }

    // MARK: - Login item

    func setLoginItem(_ enabled: Bool) {
        do {
            try loginItem.setEnabled(enabled)
            loginItemEnabled = loginItem.isEnabled
            loginItemMessage = loginItem.needsApproval ? "需要在系统设置中允许登录项" : nil
            bridgeLogger.log("登录自启设置为 \(enabled ? "开" : "关")，状态=\(loginItemEnabled)")
        } catch {
            loginItemEnabled = loginItem.isEnabled
            loginItemMessage = error.localizedDescription
            bridgeLogger.log("设置登录自启失败：\(error.localizedDescription)")
        }
    }

    func refreshLoginItemState() {
        loginItemEnabled = loginItem.isEnabled
    }
}
