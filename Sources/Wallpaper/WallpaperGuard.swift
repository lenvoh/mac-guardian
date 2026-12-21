import Foundation
import CoreGraphics
import AppKit

/// Reads the newest `Display is turned on` timestamp from the power log.
func readLastDisplayOnEvent() -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
    process.arguments = ["-g", "log"]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do {
        try process.run()
    } catch {
        return ""
    }
    // Read before waiting: the log is several MB, larger than the pipe buffer.
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard let text = String(data: data, encoding: .utf8) else { return "" }
    var last = ""
    for line in text.split(separator: "\n") where line.contains("Display is turned on") {
        let parts = line.split(separator: " ", omittingEmptySubsequences: true)
        if parts.count >= 2 { last = String(parts[0]) + " " + String(parts[1]) }
    }
    return last
}

/// Runs a command and returns `(exit code, trimmed stderr)`.
///
/// The stderr pipe MUST be bound to the process before `run()`. An unbound
/// `Pipe` keeps its write end open in this process, so reading the pipe to EOF
/// would block forever — leaving the recovery spinner stuck in the UI.
func runCommand(_ executable: String, _ arguments: [String], timeout: TimeInterval = 5) -> (Int32, String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let errPipe = Pipe()
    process.standardError = errPipe
    process.standardOutput = Pipe()
    let exited = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in exited.signal() }
    do {
        try process.run()
    } catch {
        return (127, error.localizedDescription)
    }
    if exited.wait(timeout: .now() + timeout) == .timedOut {
        process.terminate()
        _ = exited.wait(timeout: .now() + 1)
        return (124, "命令执行超时（\(Int(timeout)) 秒）")
    }
    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let err = String(data: errData, encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return (process.terminationStatus, err)
}

func killWindowManager() -> (Int32, String) {
    runCommand("/usr/bin/killall", ["WindowManager"])
}

/// Keeps the wallpaper-wake workaround alive inside the menu bar app.
///
/// Pure event-driven: no polling timer at all. Candidates come from the unlock
/// notification (the "lock screen → return" path this workaround targets),
/// screen/system wake notifications and display reconfiguration callbacks.
/// Bursts are coalesced, and only then is the power log read (~0.55 s CPU) to
/// confirm a genuinely new "Display is turned on" event. No pmset read happens
/// at startup, on auto-toggle or while the display stays idle.
final class WallpaperGuard {
    private let queue = DispatchQueue(label: "local.mac-guardian.wallpaper")
    private let logger: FileLogger
    private let stateReader: () -> String
    private let killer: () -> (Int32, String)
    private let settleDelay: TimeInterval
    private let onSnapshot: (WallpaperSnapshot) -> Void

    private var snapshot = WallpaperSnapshot(autoEnabled: true)
    private var tracker: WallpaperEventTracker
    private var autoEnabled = true
    private var pendingWork: DispatchWorkItem?
    private var recoveryGeneration = 0
    private var currentRecoveryIsManual = false
    private var started = false
    private var published: WallpaperSnapshot?

    init(logger: FileLogger,
         stateReader: @escaping () -> String = readLastDisplayOnEvent,
         killer: @escaping () -> (Int32, String) = killWindowManager,
         settleDelay: TimeInterval = 6.0,
         reference: Date = Date(),
         onSnapshot: @escaping (WallpaperSnapshot) -> Void) {
        self.logger = logger
        self.stateReader = stateReader
        self.killer = killer
        self.settleDelay = settleDelay
        self.tracker = WallpaperEventTracker(reference: reference)
        self.onSnapshot = onSnapshot
    }

    var testHook_snapshot: WallpaperSnapshot { queue.sync { snapshot } }
#if DEBUG
    /// Drives the same coalescing path the real notifications use.
    func testHook_noteCandidate(_ source: String) { noteCandidate(source: source) }
    func testHook_setAuto(_ enabled: Bool) { setAutoEnabled(enabled) }
#endif

    func start(autoEnabled: Bool) {
        queue.async { [weak self] in
            guard let self, !self.started else { return }
            self.started = true
            self.autoEnabled = autoEnabled
            self.snapshot.autoEnabled = autoEnabled
            self.snapshot.baselineReady = true
            self.installObserversLocked()
            self.logger.log("壁纸守护启动（事件驱动：解锁/屏幕唤醒/显示重配，无轮询）；自动恢复=\(autoEnabled ? "开" : "关")")
            self.publish(self.snapshot)
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.pendingWork?.cancel()
            self.pendingWork = nil
            self.started = false
        }
    }

    func setAutoEnabled(_ enabled: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.autoEnabled != enabled else { return }
            self.autoEnabled = enabled
            self.snapshot.autoEnabled = enabled
            self.pendingWork?.cancel()
            self.pendingWork = nil
            if !enabled {
                // Cancel a pending automatic recovery; manual ones may finish.
                if self.snapshot.isRecovering && !self.currentRecoveryIsManual {
                    self.recoveryGeneration += 1
                    self.snapshot.isRecovering = false
                    self.snapshot.recoveringDetail = nil
                }
                self.logger.log("壁纸自动恢复已关闭")
            } else {
                // Events logged before now must not trigger a late recovery.
                self.tracker.setReference(Date())
                self.logger.log("壁纸自动恢复已开启；忽略此前发生的显示事件")
            }
            self.publish(self.snapshot)
        }
    }

    /// User-initiated recovery: restarts WindowManager immediately (no 6 s settle wait).
    func triggerManual() {
        queue.async { [weak self] in
            guard let self else { return }
            self.recoveryGeneration += 1
            self.currentRecoveryIsManual = true
            self.pendingWork?.cancel()
            self.pendingWork = nil
            self.snapshot.isRecovering = true
            self.snapshot.recoveringDetail = "正在手动重启窗口管理器…"
            self.publish(self.snapshot)
            self.logger.log("手动触发壁纸恢复")
            self.performKill(manual: true)
        }
    }

    // MARK: - Detection (event driven only)

    private func installObserversLocked() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification,
                                    object: nil, queue: nil) { [weak self] _ in
            self?.noteCandidate(source: "屏幕唤醒")
        }
        workspaceCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                    object: nil, queue: nil) { [weak self] _ in
            self?.noteCandidate(source: "系统唤醒")
        }

        // Posted by loginwindow when the user returns from the lock screen.
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil, queue: nil) { [weak self] _ in
            self?.noteCandidate(source: "锁屏解锁")
        }

        CGDisplayRegisterReconfigurationCallback({ _, _, userInfo in
            guard let userInfo else { return }
            let guardObject = Unmanaged<WallpaperGuard>.fromOpaque(userInfo).takeUnretainedValue()
            guardObject.noteCandidate(source: "显示重配置")
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    /// Coalesce the burst of notifications a single wake/unlock produces.
    private func noteCandidate(source: String) {
        queue.async { [weak self] in
            guard let self, self.autoEnabled, self.started else { return }
            self.pendingWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.evaluateCandidate(source: source)
            }
            self.pendingWork = work
            self.queue.asyncAfter(deadline: .now() + 0.25, execute: work)
        }
    }

    private func evaluateCandidate(source: String) {
        guard autoEnabled, snapshot.baselineReady else { return }
        let newest = stateReader()
        guard let event = tracker.observe(newest) else { return }
        snapshot.lastEvent = event
        beginRecovery(event: event, manual: false, source: source)
    }

    private func beginRecovery(event: String, manual: Bool, source: String) {
        recoveryGeneration += 1
        let generation = recoveryGeneration
        currentRecoveryIsManual = manual
        snapshot.isRecovering = true
        snapshot.recoveringDetail = "检测到显示器点亮，\(Int(settleDelay)) 秒后重启窗口管理器"
        publish(snapshot)

        if manual {
            logger.log("显示器点亮事件 \(event)（\(source)）；等待 \(Int(settleDelay)) 秒后重启 WindowManager")
        } else {
            logger.log("检测到显示器点亮（\(event)，来源：\(source)）；\(Int(settleDelay)) 秒后重启 WindowManager")
        }
        queue.asyncAfter(deadline: .now() + settleDelay) { [weak self] in
            guard let self, self.recoveryGeneration == generation, self.autoEnabled else { return }
            self.performKill(manual: manual)
        }
    }

    private func performKill(manual: Bool) {
        let (rc, err) = killer()
        snapshot.isRecovering = false
        snapshot.recoveringDetail = nil
        snapshot.lastRecoveryAt = Date()
        snapshot.lastRecoverySucceeded = rc == 0
        snapshot.lastRecoveryWasManual = manual
        snapshot.lastError = rc == 0 ? nil : (err.isEmpty ? "退出码 \(rc)" : err)
        if rc == 0 {
            logger.log("重启 WindowManager 完成（\(manual ? "手动" : "自动")），rc=0")
        } else {
            logger.log("重启 WindowManager 失败（\(manual ? "手动" : "自动")），rc=\(rc)\(err.isEmpty ? "" : "，stderr=\(err)")")
        }
        publish(snapshot)
    }

    /// Only forward snapshots that actually changed, so the menu bar icon is
    /// not re-rendered for an identical state.
    private func publish(_ value: WallpaperSnapshot) {
        if let published, published == value { return }
        published = value
        onSnapshot(value)
    }
}
