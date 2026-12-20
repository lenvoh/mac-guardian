import AppKit
import SwiftUI
import Combine

/// Owns the menu bar item: draws the single shield + two status dots icon, keeps
/// tooltip and accessibility text in sync, and toggles the popover on click.
final class StatusItemController: NSObject {
    private let model: AppModel
    private let statusItem: NSStatusItem
    private let popover = NSPopover()
    private var cancellables = Set<AnyCancellable>()
    private var appearanceObservation: NSKeyValueObservation?
    private var iconCache: [String: NSImage] = [:]
    private var lastIconKey: String?
    private var lastTooltip: String?
    private var lastAccessibility: String?

    init(model: AppModel) {
        self.model = model
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        let hosting = NSHostingController(rootView: PopoverView(model: model))
        // Without this, NSHostingController reports a placeholder height at show time and
        // AppKit anchors the popover to that stale height (leaving a gap below the menu bar).
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting
        popover.behavior = .transient
        popover.animates = false

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleNone

            // Re-tint the shield ink when the menu bar switches between light and dark.
            appearanceObservation = button.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async { self?.refreshAppearance() }
            }
            DistributedNotificationCenter.default.addObserver(
                forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
                object: nil, queue: .main
            ) { [weak self] _ in
                self?.refreshAppearance()
            }
        }

        model.$wallpaper
            .combineLatest(model.$soundBridge)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _ in self?.refreshAppearance() }
            .store(in: &cancellables)
        refreshAppearance()
    }

    private func refreshAppearance() {
        let wallpaperStatus = WallpaperStatus.classify(model.wallpaper)
        let soundBridgeStatus = SoundBridgeStatus.classify(model.soundBridge)
        guard let button = statusItem.button else { return }
        let barIsDark = button.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let iconKey = "\(wallpaperStatus.level.rawValue)|\(soundBridgeStatus.level.rawValue)|\(barIsDark ? "d" : "l")"

        // Rendering the shield + dots with lockFocus is expensive; only do it
        // when the levels or the bar appearance actually changed, and reuse the
        // cached image otherwise.
        if iconKey != lastIconKey {
            let image: NSImage
            if let cached = iconCache[iconKey] {
                image = cached
            } else {
                image = Self.combinedIcon(wallpaper: wallpaperStatus.level,
                                          soundBridge: soundBridgeStatus.level,
                                          barIsDark: barIsDark)
                iconCache[iconKey] = image
            }
            button.image = image
            lastIconKey = iconKey
        }

        let combined = "壁纸：\(wallpaperStatus.text)；SoundBridge：\(soundBridgeStatus.text)"
        if combined != lastTooltip {
            button.toolTip = combined
            lastTooltip = combined
        }
        let label = "Mac 守护精灵状态，\(combined)"
        if label != lastAccessibility {
            button.setAccessibilityLabel(label)
            lastAccessibility = label
        }
    }

    /// Development-only: opens the popover programmatically so the layout can be
    /// screenshotted without synthesising mouse events (`--show-panel`).
    func showPopover() {
        guard let button = statusItem.button, !popover.isShown else { return }
        popover.behavior = .applicationDefined // keep open while another app owns focus
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        NSApp.activate(ignoringOtherApps: true)
        model.refreshLoginItemState()
        model.refreshSoundBridge()
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            NSApp.activate(ignoringOtherApps: true)
            model.refreshLoginItemState()
            // SoundBridge is manual-only: probe once when the panel opens.
            model.refreshSoundBridge()
        }
    }

    // MARK: - Icon drawing

    static func nsColor(for level: StatusLevel) -> NSColor {
        switch level {
        case .green: return .systemGreen
        case .orange: return .systemOrange
        case .gray: return .systemGray
        case .red: return .systemRed
        case .blue: return .systemBlue
        }
    }

    /// Single compact glyph: a shield with two status dots on its right side.
    /// Top dot = wallpaper, bottom dot = SoundBridge (same order as the popover).
    static func combinedIcon(wallpaper: StatusLevel, soundBridge: StatusLevel, barIsDark: Bool) -> NSImage {
        let size = NSSize(width: 22, height: 18)
        let image = NSImage(size: size)
        image.lockFocus()

        let ink = barIsDark ? NSColor.white.withAlphaComponent(0.95)
                            : NSColor.black.withAlphaComponent(0.85)
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        if let shield = NSImage(systemSymbolName: "shield.fill", accessibilityDescription: "守护")?
            .withSymbolConfiguration(config) {
            tinted(shield, ink)
                .draw(in: NSRect(x: 0.5, y: 1, width: 16, height: 16),
                      from: .zero, operation: .sourceOver, fraction: 1.0)
        }

        let dotSide: CGFloat = 5.4
        for (level, y) in [(wallpaper, CGFloat(10.4)), (soundBridge, CGFloat(3.2))] {
            let rect = NSRect(x: 16.6, y: y, width: dotSide, height: dotSide)
            nsColor(for: level).setFill()
            NSBezierPath(ovalIn: rect).fill()
        }

        image.unlockFocus()
        image.isTemplate = false
        return image
    }

    private static func tinted(_ symbol: NSImage, _ color: NSColor) -> NSImage {
        let image = symbol.copy() as! NSImage
        image.lockFocus()
        color.set()
        NSRect(origin: .zero, size: image.size).fill(using: .sourceAtop)
        image.unlockFocus()
        image.isTemplate = false
        return image
    }
}
