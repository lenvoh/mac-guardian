import Foundation

/// Swift port of `watchdog.py`'s state machine, wrapped as a long-lived object
/// owned by the menu bar app.
///
/// Semantics preserved from the old one-shot script:
///  * never auto-open SoundBridge when the App is not running (auto mode);
///  * never override another output (speakers, headphones, ...);
///  * never act when the target HDMI device is absent;
///  * same grace periods, cooldown, restart windows and outcomes.
///
/// Changed for the menu bar app (confirmed requirements):
///  * no background polling at all — the engine only probes when the popover
///    opens (status refresh) or when the user clicks "恢复" (manual recovery);
///  * a manual "恢复" click opens SoundBridge if it is not running and then
///    recovers, but still never switches away from another selected output;
///  * state file is written only when something meaningful changed.
final class RecoveryEngine {
    private let env: SoundBridgeEnvironment
    private let stateURL: URL
    private let logger: FileLogger
    private let now: () -> Double
    private let sleep: (Double) -> Void
    private let onObservation: (SoundBridgeObservation) -> Void
    private let queue = DispatchQueue(label: "local.mac-guardian.soundbridge")

    private var state: RecoveryState
    private var lastObservation: SoundBridgeObservation?
    private var lastPublished: SoundBridgeObservation?
    private var lastSavedState: RecoveryState?
    private var lastSavedAt: Double = 0
    private var isManualRunning = false
    private var manualDetail: String?

    /// Heartbeat-only changes (`lastHealthyAt`) are persisted at most this often.
    private static let healthyPersistInterval: Double = 300
#if DEBUG
    private(set) var testSaveCount = 0
#endif

    init(env: SoundBridgeEnvironment,
         stateURL: URL = AppPaths.soundBridgeState,
         logger: FileLogger,
         now: @escaping () -> Double = { Date().timeIntervalSince1970 },
         sleep: @escaping (Double) -> Void = { Thread.sleep(forTimeInterval: $0) },
         onObservation: @escaping (SoundBridgeObservation) -> Void) {
        self.env = env
        self.stateURL = stateURL
        self.logger = logger
        self.now = now
        self.sleep = sleep
        self.onObservation = onObservation
        self.state = RecoveryEngine.loadState(from: stateURL)
        // Migrate the target HDMI UID once from the legacy watchdog state.
        if state.targetPhysicalUID == nil || state.targetPhysicalUID?.isEmpty == true,
           let legacy = env.legacyNativeTarget() {
            state.targetPhysicalUID = disarmUID(legacy.uid)
            state.armed = legacy.armed
            logger.log("已从旧 watchdog state.json 迁移目标输出：\(state.targetPhysicalUID ?? "")（armed=\(state.armed)）")
            saveState()
        }
        self.lastSavedState = state
        self.lastSavedAt = self.now()
    }

    // MARK: - Public control (called from the UI side)

    /// One-shot status refresh (menu popover opened / app launched / after a
    /// manual recovery). There is no repeating timer: SoundBridge is never
    /// probed in the background.
    func refreshNow() {
        queue.async { [weak self] in self?.refresh() }
    }

    /// User clicked "恢复". Opens SoundBridge if needed, runs the manual loop.
    func runManual() {
        queue.async { [weak self] in self?._runManual() }
    }

    // MARK: - Persistence

    private static func loadState(from url: URL) -> RecoveryState {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(RecoveryState.self, from: data) else {
            return RecoveryState()
        }
        return decoded
    }

    private func saveState() {
        do {
            try FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(state)
            try data.write(to: stateURL, options: .atomic)
#if DEBUG
            testSaveCount += 1
#endif
        } catch {
            logger.log("保存 SoundBridge 状态失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Observation

    private func buildObservation(snapshot: AudioSnapshot?, probeSucceeded: Bool,
                                  appPids: [Int], hostPids: [Int],
                                  lifecycle: Lifecycle?, now: Double) -> SoundBridgeObservation {
        SoundBridgeObservation(
            probeSucceeded: probeSucceeded,
            snapshot: snapshot,
            appRunning: !appPids.isEmpty,
            hostPids: hostPids,
            hostReady: isHostReady(hostPids: hostPids, lifecycle: lifecycle, now: now),
            lifecycle: lifecycle,
            targetPhysicalUID: state.targetPhysicalUID,
            targetArmed: state.armed,
            lastOutcome: state.lastOutcome,
            lastHealthyAt: state.lastHealthyAt)
    }

    private func record(_ st: inout RecoveryState, snapshot: AudioSnapshot?, probeSucceeded: Bool,
                        appPids: [Int], hostPids: [Int], lifecycle: Lifecycle?, now: Double) {
        self.state = st
        persistIfNeeded(now: now)
        let obs = buildObservation(snapshot: snapshot, probeSucceeded: probeSucceeded,
                                   appPids: appPids, hostPids: hostPids,
                                   lifecycle: lifecycle, now: now)
        self.lastObservation = obs
        self.publish()
    }

    /// Writes the state file only when something other than the healthy
    /// timestamp changed, or when a heartbeat-only change is at least
    /// `healthyPersistInterval` old. Keeps idle/manual sessions from rewriting
    /// a JSON file on every probe.
    private func persistIfNeeded(now: Double) {
        if let saved = lastSavedState,
           Self.sameExceptHealthy(saved, state),
           now - lastSavedAt < Self.healthyPersistInterval {
            return
        }
        saveState()
        lastSavedState = state
        lastSavedAt = now
    }

    private static func sameExceptHealthy(_ a: RecoveryState, _ b: RecoveryState) -> Bool {
        a.version == b.version &&
        a.armed == b.armed &&
        a.targetPhysicalUID == b.targetPhysicalUID &&
        a.lastOutcome == b.lastOutcome &&
        a.lastActionAt == b.lastActionAt &&
        a.lastActionKind == b.lastActionKind &&
        a.unhealthySince == b.unhealthySince &&
        a.missingProxySince == b.missingProxySince &&
        a.hostRestartTimes == b.hostRestartTimes &&
        a.appRestartTimes == b.appRestartTimes
    }

    private func publish() {
        var obs = lastObservation ?? SoundBridgeObservation()
        obs.isRecovering = isManualRunning
        obs.recoveringDetail = isManualRunning ? (manualDetail ?? "正在恢复 SoundBridge 输出") : nil
        // The healthy timestamp changes on every probe; do not wake the UI for
        // an otherwise identical observation.
        if let lastPublished, Self.sameObservation(lastPublished, obs) { return }
        lastPublished = obs
        onObservation(obs)
    }

    private static func sameObservation(_ a: SoundBridgeObservation, _ b: SoundBridgeObservation) -> Bool {
        var x = a
        var y = b
        x.lastHealthyAt = nil
        y.lastHealthyAt = nil
        return x == y
    }

    // MARK: - Read-only refresh

    private func refresh() {
        let now = self.now()
        let appPids = env.pids(of: SoundBridgeConstants.appProcessName)
        let hostPids = env.pids(of: SoundBridgeConstants.hostProcessName)
        let lifecycle = env.readDeviceState()?.lifecycle
        do {
            let snap = try env.probe()
            lastObservation = buildObservation(snapshot: snap, probeSucceeded: true,
                                               appPids: appPids, hostPids: hostPids,
                                               lifecycle: lifecycle, now: now)
        } catch {
            lastObservation = buildObservation(snapshot: nil, probeSucceeded: false,
                                               appPids: appPids, hostPids: hostPids,
                                               lifecycle: lifecycle, now: now)
        }
        publish()
    }

    private func refreshAndPublish() {
        refresh()
    }

    // MARK: - Tick (port of watchdog.py tick())

    private func tick(manual: Bool) {
        let now = self.now()
        var st = self.state
        let appPids = env.pids(of: SoundBridgeConstants.appProcessName)
        let hostPids = env.pids(of: SoundBridgeConstants.hostProcessName)

        let snap: AudioSnapshot
        do {
            snap = try env.probe()
        } catch {
            logger.log("读取 CoreAudio 状态失败: \(error)")
            st.lastOutcome = Outcome.probeFailed.rawValue
            record(&st, snapshot: nil, probeSucceeded: false, appPids: appPids, hostPids: hostPids,
                   lifecycle: env.readDeviceState()?.lifecycle, now: now)
            return
        }

        let defaultUID = snap.defaultDevice?.uid

        // First run: remember which HDMI physical device this Mac uses with SoundBridge.
        if st.targetPhysicalUID == nil || st.targetPhysicalUID?.isEmpty == true {
            let deviceState = env.readDeviceState()
            if let candidate = discoverTargetPhysicalUID(defaultUID: defaultUID,
                                                         deviceState: deviceState,
                                                         legacyTargetUID: nil) {
                st.targetPhysicalUID = candidate
                st.armed = true
            }
        }

        guard let target = st.targetPhysicalUID, !target.isEmpty, st.armed else {
            st.lastOutcome = Outcome.disarmed.rawValue
            record(&st, snapshot: snap, probeSucceeded: true, appPids: appPids, hostPids: hostPids,
                   lifecycle: env.readDeviceState()?.lifecycle, now: now)
            return
        }

        let proxyUID = target + SoundBridgeConstants.proxySuffix
        let proxy = snap.device(uid: proxyUID)
        let physical = snap.device(uid: target)
        let lifecycle = env.readDeviceState()?.lifecycle

        // 1. App not running: never fight an explicit "Quit SoundBridge".
        if appPids.isEmpty {
            st.lastOutcome = Outcome.appNotRunning.rawValue
            st.unhealthySince = nil
            record(&st, snapshot: snap, probeSucceeded: true, appPids: appPids, hostPids: hostPids,
                   lifecycle: lifecycle, now: now)
            return
        }

        // 2. TV/HDMI disconnected: wait for it to come back.
        if physical == nil {
            st.lastOutcome = Outcome.hdmiAbsent.rawValue
            st.unhealthySince = nil
            st.missingProxySince = nil
            record(&st, snapshot: snap, probeSucceeded: true, appPids: appPids, hostPids: hostPids,
                   lifecycle: lifecycle, now: now)
            return
        }

        let hostReady = isHostReady(hostPids: hostPids, lifecycle: lifecycle, now: now)

        // 3. Proxy present and already default: only Host liveness can be wrong.
        if let proxy, defaultUID == proxyUID {
            if hostReady {
                let pidsText = hostPids.map(String.init).joined(separator: ", ")
                st.markHealthy(now: now,
                               detail: "SoundBridge 代理 \(proxy.name) 在线且为默认输出（Host \(pidsText)）") { [logger] message in
                    logger.log(message)
                }
                record(&st, snapshot: snap, probeSucceeded: true, appPids: appPids, hostPids: hostPids,
                       lifecycle: lifecycle, now: now)
                return
            }
            if st.unhealthySince == nil {
                st.unhealthySince = now - (manual ? SoundBridgeConstants.unhealthyGrace : 0)
                st.lastOutcome = Outcome.hostUnhealthyGrace.rawValue
            }
            if now - (st.unhealthySince ?? now) < SoundBridgeConstants.unhealthyGrace {
                st.lastOutcome = Outcome.hostUnhealthyGrace.rawValue
                record(&st, snapshot: snap, probeSucceeded: true, appPids: appPids, hostPids: hostPids,
                       lifecycle: lifecycle, now: now)
                return
            }
            let reason: String
            if lifecycle == nil {
                reason = "Host 生命周期状态文件缺失或无法解析"
            } else if hostPids.isEmpty {
                reason = "SoundBridge 代理仍为默认输出，但 Host 进程不存在"
            } else if let lifecycle, now - lifecycle.updatedAt > SoundBridgeConstants.heartbeatMaxAge {
                reason = String(format: "Host 心跳已 %.0f 秒未更新（outcome=%@）",
                                now - lifecycle.updatedAt, lifecycle.outcome)
            } else if let lifecycle {
                reason = "Host 持续未就绪（outcome=\(lifecycle.outcome)，detail=\(lifecycle.detail ?? "")）"
            } else {
                reason = "Host 持续未就绪"
            }
            _ = recoverHostOrApp(&st, now: now, hostPids: hostPids, reason: reason,
                                 graceSince: st.unhealthySince)
            record(&st, snapshot: snap, probeSucceeded: true, appPids: appPids, hostPids: hostPids,
                   lifecycle: lifecycle, now: now)
            return
        }

        // 4. Proxy present, default fell back to the managed TV (or is another output).
        if let proxy {
            st.missingProxySince = nil
            if defaultUID == target {
                if hostReady {
                    if env.setDefaultOutput(proxy.id) {
                        logger.log("HDMI 默认输出回退到了物理设备；已切回 SoundBridge 代理 \(proxy.name)（ID \(proxy.id)）")
                        st.lastOutcome = Outcome.restoredDefault.rawValue
                        st.lastHealthyAt = now
                        st.unhealthySince = nil
                        st.missingProxySince = nil
                        st.hostRestartTimes = []
                        st.appRestartTimes = []
                    } else {
                        logger.log("尝试把默认输出切回 SoundBridge 代理（ID \(proxy.id)）失败")
                        st.lastOutcome = Outcome.restoreDefaultFailed.rawValue
                    }
                    record(&st, snapshot: snap, probeSucceeded: true, appPids: appPids, hostPids: hostPids,
                           lifecycle: lifecycle, now: now)
                    return
                }
                if st.unhealthySince == nil {
                    st.unhealthySince = now - (manual ? SoundBridgeConstants.unhealthyGrace : 0)
                    st.lastOutcome = Outcome.hostUnhealthyGrace.rawValue
                }
                if now - (st.unhealthySince ?? now) < SoundBridgeConstants.unhealthyGrace {
                    st.lastOutcome = Outcome.hostUnhealthyGrace.rawValue
                    record(&st, snapshot: snap, probeSucceeded: true, appPids: appPids, hostPids: hostPids,
                           lifecycle: lifecycle, now: now)
                    return
                }
                let detail = lifecycle?.detail ?? "缺少状态文件"
                _ = recoverHostOrApp(&st, now: now, hostPids: hostPids,
                                     reason: "默认输出回退到物理 HDMI，且 Host 未就绪（\(detail)）",
                                     graceSince: st.unhealthySince)
                record(&st, snapshot: snap, probeSucceeded: true, appPids: appPids, hostPids: hostPids,
                       lifecycle: lifecycle, now: now)
                return
            }
            // Another output selected (speakers, headphones, another HDMI...).
            st.lastOutcome = Outcome.otherOutputSelected.rawValue
            st.unhealthySince = nil
            record(&st, snapshot: snap, probeSucceeded: true, appPids: appPids, hostPids: hostPids,
                   lifecycle: lifecycle, now: now)
            return
        }

        // 5. Proxy disappeared while the HDMI physical output is present.
        if st.missingProxySince == nil {
            st.missingProxySince = now
            let pidsText = hostPids.isEmpty ? "未运行" : hostPids.map(String.init).joined(separator: ", ")
            logger.log("检测到 SoundBridge 虚拟输出消失（HDMI \(physical?.name ?? target) 仍在，Host \(pidsText)）；准备恢复")
        }
        var graceSince = st.unhealthySince ?? st.missingProxySince ?? now
        if manual && hostPids.isEmpty {
            graceSince = now - SoundBridgeConstants.missingHostGrace
        }
        _ = recoverHostOrApp(&st, now: now, hostPids: hostPids,
                             reason: "SoundBridge 虚拟输出消失（默认输出为 \(defaultUID ?? "未知")）",
                             graceSince: graceSince)
        record(&st, snapshot: snap, probeSucceeded: true, appPids: appPids, hostPids: hostPids,
               lifecycle: lifecycle, now: now)
    }

    // MARK: - Recovery actions (port of recover_host_or_app / kill_host / restart_app)

    @discardableResult
    private func recoverHostOrApp(_ st: inout RecoveryState, now: Double, hostPids: [Int],
                                  reason: String, graceSince: Double?) -> Bool {
        let hostTimes = st.hostRestartTimes.filter { now - $0 < SoundBridgeConstants.hostRestartWindow }
        let appTimes = st.appRestartTimes.filter { now - $0 < SoundBridgeConstants.appRestartWindow }
        st.hostRestartTimes = hostTimes
        st.appRestartTimes = appTimes

        if now - st.lastActionAt < SoundBridgeConstants.hostRestartCooldown {
            st.lastOutcome = Outcome.recoveryCooldown.rawValue
            return false
        }

        if hostTimes.count >= SoundBridgeConstants.maxHostRestarts {
            if appTimes.count >= SoundBridgeConstants.maxAppRestarts {
                if st.lastOutcome != Outcome.recoverySuspended.rawValue {
                    logger.log("10 分钟内已重启 App \(appTimes.count) 次仍未恢复，暂停自动恢复，等待下一次窗口")
                }
                st.lastOutcome = Outcome.recoverySuspended.rawValue
                return false
            }
            restartApp(reason: reason + "；Host 已连续恢复 \(hostTimes.count) 次仍未成功", now: now)
            st.appRestartTimes.append(now)
            st.hostRestartTimes = []
            st.lastActionAt = now
            st.lastActionKind = "restart-app"
            st.unhealthySince = nil
            st.lastOutcome = Outcome.restartAppRequested.rawValue
            return true
        }

        if !hostPids.isEmpty {
            killHost(reason: reason, pids: hostPids)
            st.hostRestartTimes.append(now)
            st.lastActionAt = now
            st.lastActionKind = "restart-host"
            st.unhealthySince = nil
            st.lastOutcome = Outcome.restartHostRequested.rawValue
            return true
        }

        // No Host process, but the App is running; its supervisor normally
        // relaunches the Host within ~2 s. Wait out the grace period, then
        // restart the App.
        let since = graceSince ?? now
        if now - since < SoundBridgeConstants.missingHostGrace {
            st.lastOutcome = Outcome.waitingForHostRelaunch.rawValue
            return false
        }
        if appTimes.count >= SoundBridgeConstants.maxAppRestarts {
            if st.lastOutcome != Outcome.recoverySuspended.rawValue {
                logger.log("10 分钟内已重启 App \(appTimes.count) 次仍未恢复，暂停自动恢复，等待下一次窗口")
            }
            st.lastOutcome = Outcome.recoverySuspended.rawValue
            return false
        }
        restartApp(reason: reason + "；App 仍在运行但 Host 未重新出现", now: now)
        st.appRestartTimes.append(now)
        st.hostRestartTimes = []
        st.lastActionAt = now
        st.lastActionKind = "restart-app"
        st.unhealthySince = nil
        st.lastOutcome = Outcome.restartAppRequested.rawValue
        return true
    }

    private func killHost(reason: String, pids: [Int]) {
        guard !pids.isEmpty else { return }
        for pid in pids { env.sendSignal(pid, SIGTERM) }
        let deadline = now() + 2.0
        while now() < deadline && pids.contains(where: { env.isAlive($0) }) {
            sleep(0.1)
        }
        let still = pids.filter { env.isAlive($0) }
        if still.isEmpty {
            logger.log("\(reason)；已结束 Host PID \(pids.map(String.init).joined(separator: ", "))")
        } else {
            for pid in still { env.sendSignal(pid, SIGKILL) }
            logger.log("\(reason)；Host PID \(still.map(String.init).joined(separator: ", ")) 2 秒内未退出，已强制结束")
        }
    }

    private func restartApp(reason: String, now _: Double) {
        killHost(reason: reason + "（重启 App 前清理 Host）",
                 pids: env.pids(of: SoundBridgeConstants.hostProcessName))
        let appPids = env.pids(of: SoundBridgeConstants.appProcessName)
        for pid in appPids { env.sendSignal(pid, SIGTERM) }
        let deadline = now() + 2.0
        while now() < deadline && appPids.contains(where: { env.isAlive($0) }) {
            sleep(0.1)
        }
        for pid in appPids where env.isAlive(pid) { env.sendSignal(pid, SIGKILL) }
        // If a previous Host survived the App, remove it before the new App starts.
        for pid in env.pids(of: SoundBridgeConstants.hostProcessName) {
            env.sendSignal(pid, SIGKILL)
        }
        sleep(0.3)
        let (success, error) = env.openApp(at: SoundBridgeConstants.appPath)
        if success {
            logger.log("\(reason)；已重启 SoundBridge App，等待 Host 与代理设备重建")
        } else {
            logger.log("\(reason)；重启 SoundBridge App 失败: \(error ?? "未知错误")")
        }
    }

    // MARK: - Manual run (port of watchdog.py main())

    private static let terminalOutcomes: Set<String> = [
        Outcome.healthy.rawValue,
        Outcome.hdmiAbsent.rawValue,
        Outcome.appNotRunning.rawValue,
        Outcome.otherOutputSelected.rawValue,
        Outcome.disarmed.rawValue,
        Outcome.recoverySuspended.rawValue,
    ]

    private func _runManual() {
        guard !isManualRunning else { return }
        isManualRunning = true
        manualDetail = "正在检查 SoundBridge 状态…"
        publish()

        // New behaviour (confirmed requirement): clicking 恢复 opens the App when needed.
        if env.pids(of: SoundBridgeConstants.appProcessName).isEmpty {
            logger.log("SoundBridge App 未运行；正在打开 App 后恢复")
            manualDetail = "正在打开 SoundBridge…"
            publish()
            let (success, error) = env.openApp(at: SoundBridgeConstants.appPath)
            if !success {
                logger.log("打开 SoundBridge App 失败：\(error ?? "未知错误")")
                state.lastOutcome = Outcome.appNotRunning.rawValue
                saveState()
                refreshAndPublish()
                isManualRunning = false
                manualDetail = nil
                publish()
                return
            }
            var waited = 0.0
            while waited < 3.0 && env.pids(of: SoundBridgeConstants.appProcessName).isEmpty {
                sleep(0.25)
                waited += 0.25
            }
            if env.pids(of: SoundBridgeConstants.appProcessName).isEmpty {
                logger.log("已请求打开 SoundBridge App，但 3 秒内未看到进程")
                state.lastOutcome = Outcome.appNotRunning.rawValue
                saveState()
                refreshAndPublish()
                isManualRunning = false
                manualDetail = nil
                publish()
                return
            }
            // Give the freshly launched App a moment to spawn its Host so the
            // manual branch does not mistake startup for a missing Host.
            var settle = 0.0
            while settle < 5.0 {
                let hostUp = !env.pids(of: SoundBridgeConstants.hostProcessName).isEmpty
                let fresh = env.readDeviceState()?.lifecycle.map { now() - $0.updatedAt <= SoundBridgeConstants.heartbeatMaxAge } ?? false
                if hostUp && fresh { break }
                sleep(0.25)
                settle += 0.25
            }
        }

        manualDetail = "正在检查 SoundBridge 状态…"
        tick(manual: true)

        let deadline = now() + 25.0
        while now() < deadline {
            if let outcome = state.lastOutcome, RecoveryEngine.terminalOutcomes.contains(outcome) { break }
            sleep(1.0)
            tick(manual: true)
        }
        logger.log("手动修复结束：\(outcomeText(state.lastOutcome))")
        manualDetail = nil
        isManualRunning = false
        publish()
    }

#if DEBUG
    // Synchronous hooks used only by the unit-test runner.
    func testTick(manual: Bool) { queue.sync { self.tick(manual: manual) } }
    func testRefresh() { queue.sync { self.refresh() } }
    func testRunManual() { queue.sync { self._runManual() } }
    var testState: RecoveryState { queue.sync { self.state } }
    var testObservation: SoundBridgeObservation? { queue.sync { self.lastObservation } }
#endif
}
