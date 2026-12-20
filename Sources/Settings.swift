import Foundation

enum SettingsKey {
    static let autoWallpaper = "autoWallpaperRecovery"
    /// Legacy key from when SoundBridge was polled in the background; kept only
    /// so old preference files stay readable. It is no longer consulted.
    static let legacyAutoSoundBridge = "autoSoundBridgeRecovery"
}

/// User preferences persisted in UserDefaults.
/// Wallpaper auto recovery defaults to ON; SoundBridge is manual-only.
/// `--no-auto` is a development-only override that disables automatic
/// wallpaper recovery for the lifetime of that launch without touching the
/// persisted preferences.
final class Settings {
    static let shared = Settings()
    private let defaults = UserDefaults.standard
    let noAutoOverride: Bool

    private init() {
        defaults.register(defaults: [
            SettingsKey.autoWallpaper: true,
        ])
        noAutoOverride = CommandLine.arguments.contains("--no-auto")
    }

    var autoWallpaper: Bool {
        get { defaults.bool(forKey: SettingsKey.autoWallpaper) }
        set { defaults.set(newValue, forKey: SettingsKey.autoWallpaper) }
    }

    var effectiveAutoWallpaper: Bool { autoWallpaper && !noAutoOverride }
}
