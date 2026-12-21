import Foundation

// MARK: - Mini test harness

var passed = 0
var failed = 0
var currentTest = ""

func check(_ condition: Bool, _ message: String = "", file: String = #file, line: Int = #line) {
    if condition {
        passed += 1
    } else {
        failed += 1
        print("  FAIL [\(currentTest)] \(message) (line \(line))")
    }
}

func checkEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "", line: Int = #line) {
    if actual == expected {
        passed += 1
    } else {
        failed += 1
        print("  FAIL [\(currentTest)] \(message): expected \(expected), got \(actual) (line \(line))")
    }
}

func test(_ name: String, _ body: () -> Void) {
    currentTest = name
    let before = failed
    body()
    print(failed == before ? "PASS  \(name)" : "FAIL  \(name)")
}

// MARK: - Fixtures

let TV_UID = "TV-UID"
let PROXY_UID = TV_UID + "-soundbridge"

func makeSnapshot(defaultID: UInt32, includePhysical: Bool = true, includeProxy: Bool = true,
                  includeSpeaker: Bool = true) -> AudioSnapshot {
    var devices: [AudioDevice] = []
    func add(_ id: UInt32, _ name: String, _ uid: String, _ transport: String) {
        devices.append(AudioDevice(id: id, uid: uid, name: name, manufacturer: "", transport: transport,
                                   outputChannels: 2, isDefaultOutput: id == defaultID,
                                   isDefaultSystemOutput: id == defaultID))
    }
    if includePhysical { add(89, "SONY TV  *30", TV_UID, "hdmi") }
    if includeProxy { add(104, "SONY TV  *30 (SoundBridge)", PROXY_UID, "virt") }
    if includeSpeaker { add(83, "Mac mini扬声器", "BuiltInSpeakerDevice", "bltn") }
    return AudioSnapshot(defaultOutputID: defaultID, defaultSystemOutputID: defaultID, devices: devices)
}

func makeObs(snapshot: AudioSnapshot?, appRunning: Bool = true, hostPids: [Int] = [10],
             hostReady: Bool = true, target: String? = TV_UID, armed: Bool = true,
             probeSucceeded: Bool = true, lastOutcome: String? = nil,
             isRecovering: Bool = false) -> SoundBridgeObservation {
    SoundBridgeObservation(probeSucceeded: probeSucceeded, snapshot: snapshot, appRunning: appRunning,
                           hostPids: hostPids, hostReady: hostReady, lifecycle: nil,
                           targetPhysicalUID: target, targetArmed: armed, lastOutcome: lastOutcome,
                           lastHealthyAt: nil, isRecovering: isRecovering, recoveringDetail: nil)
}

final class FakeClock {
    var t: Double
    init(_ t: Double = 1000) { self.t = t }
}

final class FakeEnv: SoundBridgeEnvironment {
    var audio: AudioSnapshot? = makeSnapshot(defaultID: 104)
    var probeError: Error?
    var processes: [String: [Int]] = ["SoundBridgeApp": [700], "SoundBridgeHost": [500]]
    var alive: Set<Int> = [700, 500]
    var setDefaultResult = true
    var setDefaultCalls: [UInt32] = []
    var signals: [(pid: Int, sig: Int32)] = []
    var openResult = true
    var openCalls: [String] = []
    var openBehavior: (() -> Void)?
    var signalBehavior: ((Int, Int32) -> Void)?
    var deviceStore: DeviceStatePayload? = DeviceStatePayload(
        lifecycle: Lifecycle(updatedAt: 1000, outcome: "ready", detail: nil),
        activeDeviceUID: TV_UID, managedProxyUID: nil, systemDefaultOutputUID: nil)
    var legacy: (uid: String, armed: Bool)?
    var autoFreshLifecycle = false
    var clock: FakeClock = FakeClock()

    func probe() throws -> AudioSnapshot {
        if let probeError { throw probeError }
        guard let audio else { throw CoreAudioError.propertyReadFailed(-1) }
        return audio
    }

    func pids(of name: String) -> [Int] { processes[name] ?? [] }

    func setDefaultOutput(_ id: UInt32) -> Bool {
        setDefaultCalls.append(id)
        if setDefaultResult {
            // Simulate the system switching the default output.
            if let current = audio {
                let devices = current.devices.map { d in
                    AudioDevice(id: d.id, uid: d.uid, name: d.name, manufacturer: d.manufacturer,
                                transport: d.transport, outputChannels: d.outputChannels,
                                isDefaultOutput: d.id == id, isDefaultSystemOutput: d.id == id)
                }
                audio = AudioSnapshot(defaultOutputID: id, defaultSystemOutputID: id, devices: devices)
            }
        }
        return setDefaultResult
    }

    func isAlive(_ pid: Int) -> Bool { alive.contains(pid) }

    @discardableResult
    func sendSignal(_ pid: Int, _ signal: Int32) -> Bool {
        signals.append((pid, signal))
        if let signalBehavior {
            signalBehavior(pid, signal)
            return true
        }
        if signal == SIGTERM || signal == SIGKILL {
            alive.remove(pid)
            for (name, list) in processes {
                processes[name] = list.filter { $0 != pid }
            }
        }
        return true
    }

    func openApp(at path: String) -> (success: Bool, error: String?) {
        openCalls.append(path)
        if openResult { openBehavior?() }
        return (openResult, openResult ? nil : "fake open failure")
    }

    func readDeviceState() -> DeviceStatePayload? {
        if autoFreshLifecycle {
            return DeviceStatePayload(lifecycle: Lifecycle(updatedAt: clock.t, outcome: "ready", detail: nil),
                                      activeDeviceUID: TV_UID, managedProxyUID: nil,
                                      systemDefaultOutputUID: nil)
        }
        return deviceStore
    }

    func legacyNativeTarget() -> (uid: String, armed: Bool)? { legacy }
}

func makeEngine(env: FakeEnv, clock: FakeClock, stateURL: URL? = nil,
                observations: NSMutableArray? = nil) -> RecoveryEngine {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("mac-guardian-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = stateURL ?? dir.appendingPathComponent("state.json")
    let logger = FileLogger(url: dir.appendingPathComponent("test.log"))
    return RecoveryEngine(env: env, stateURL: url, logger: logger,
                          now: { clock.t },
                          sleep: { interval in clock.t += max(interval, 0.1) },
                          onObservation: { obs in observations?.add(obs) })
}

// MARK: - WallpaperEventTracker tests

test("wallpaper tracker: events before reference time never trigger") {
    let ref = WallpaperEventTracker.parse("2026-12-20 16:40:00")!
    var tracker = WallpaperEventTracker(reference: ref)
    checkEqual(tracker.observe("2026-12-20 16:31:31"), nil, "historical event must not trigger")
    checkEqual(tracker.observe("2026-12-20 16:40:00"), nil, "event at reference instant must not trigger")
    checkEqual(tracker.observe("2026-12-20 17:00:00"), "2026-12-20 17:00:00", "new event after launch triggers")
    checkEqual(tracker.observe("2026-12-20 17:00:00"), nil, "same event repeated must not trigger")
    checkEqual(tracker.observe(""), nil, "empty read must not trigger")
    checkEqual(tracker.observe("garbage"), nil, "unparseable read must not trigger")
    checkEqual(tracker.observe("2026-12-20 17:05:00"), "2026-12-20 17:05:00", "next new event triggers")
}

test("wallpaper tracker: moving reference forward ignores earlier events") {
    let ref = WallpaperEventTracker.parse("2026-12-20 16:40:00")!
    var tracker = WallpaperEventTracker(reference: ref)
    checkEqual(tracker.observe("2026-12-20 17:00:00"), "2026-12-20 17:00:00")
    // Re-enabling auto after a wake happened while disabled: ignore that event.
    tracker.setReference(WallpaperEventTracker.parse("2026-12-20 17:10:00")!)
    checkEqual(tracker.observe("2026-12-20 17:00:00"), nil, "event before re-enable must not fire late")
    checkEqual(tracker.observe("2026-12-20 17:12:00"), "2026-12-20 17:12:00", "later wake triggers again")
}

test("wallpaper status classification") {
    var s = WallpaperSnapshot(autoEnabled: true)
    var st = WallpaperStatus.classify(s)
    checkEqual(st.level, .green)
    checkEqual(st.text, "自动守护中")
    check(st.canRestore)

    s.autoEnabled = false
    st = WallpaperStatus.classify(s)
    checkEqual(st.level, .gray)
    check(st.canRestore)

    s = WallpaperSnapshot(autoEnabled: true, isRecovering: true, recoveringDetail: "x")
    st = WallpaperStatus.classify(s)
    checkEqual(st.level, .blue)
    check(!st.canRestore)

    s = WallpaperSnapshot(autoEnabled: true, lastRecoverySucceeded: false, lastError: "退出码 1")
    st = WallpaperStatus.classify(s)
    checkEqual(st.level, .red)
    checkEqual(st.text, "恢复失败")

    let at = Date(timeIntervalSince1970: 1_700_000_000)
    s = WallpaperSnapshot(autoEnabled: true, lastRecoveryAt: at, lastRecoverySucceeded: true)
    st = WallpaperStatus.classify(s)
    checkEqual(st.level, .green)
    check(st.text.contains("自动守护中 · 上次 "))
}

// MARK: - SoundBridge pure helpers

test("uid discovery order") {
    let ds = DeviceStatePayload(lifecycle: nil, activeDeviceUID: "A", managedProxyUID: "B", systemDefaultOutputUID: nil)
    checkEqual(discoverTargetPhysicalUID(defaultUID: "X-soundbridge", deviceState: ds, legacyTargetUID: "L"), "X")
    checkEqual(discoverTargetPhysicalUID(defaultUID: "X", deviceState: ds, legacyTargetUID: "L"), "A")
    let ds2 = DeviceStatePayload(lifecycle: nil, activeDeviceUID: nil, managedProxyUID: "B-soundbridge", systemDefaultOutputUID: nil)
    checkEqual(discoverTargetPhysicalUID(defaultUID: nil, deviceState: ds2, legacyTargetUID: "L"), "B")
    checkEqual(discoverTargetPhysicalUID(defaultUID: nil, deviceState: nil, legacyTargetUID: "L-soundbridge"), "L")
    checkEqual(discoverTargetPhysicalUID(defaultUID: nil, deviceState: nil, legacyTargetUID: nil), nil)
    checkEqual(disarmUID("plain"), "plain")
}

test("heartbeat and host readiness") {
    let fresh = Lifecycle(updatedAt: 990, outcome: "ready", detail: nil)
    check(heartbeatFresh(fresh, now: 1000), "5 s old is fresh")
    check(heartbeatFresh(Lifecycle(updatedAt: 985, outcome: "ready", detail: nil), now: 1000), "15 s boundary")
    check(!heartbeatFresh(Lifecycle(updatedAt: 984, outcome: "ready", detail: nil), now: 1000), "16 s is stale")
    check(!heartbeatFresh(nil, now: 1000))
    check(isHostReady(hostPids: [1], lifecycle: fresh, now: 1000))
    check(!isHostReady(hostPids: [], lifecycle: fresh, now: 1000), "no host pid")
    check(!isHostReady(hostPids: [1], lifecycle: Lifecycle(updatedAt: 990, outcome: "starting", detail: nil), now: 1000), "not ready")
    check(!isHostReady(hostPids: [1], lifecycle: Lifecycle(updatedAt: 950, outcome: "ready", detail: nil), now: 1000), "stale heartbeat")
}

test("soundbridge status classification") {
    checkEqual(SoundBridgeStatus.classify(nil).level, .gray)

    var status = SoundBridgeStatus.classify(makeObs(snapshot: makeSnapshot(defaultID: 104)))
    checkEqual(status.level, .green)
    checkEqual(status.text, "虚拟输出正常")
    check(status.canRestore)

    status = SoundBridgeStatus.classify(makeObs(snapshot: makeSnapshot(defaultID: 104), hostReady: false))
    checkEqual(status.level, .orange)
    checkEqual(status.text, "Host 未就绪")

    status = SoundBridgeStatus.classify(makeObs(snapshot: makeSnapshot(defaultID: 89)))
    checkEqual(status.level, .orange)
    checkEqual(status.text, "输出已回退到电视")
    check(status.canRestore)

    status = SoundBridgeStatus.classify(makeObs(snapshot: makeSnapshot(defaultID: 83)))
    checkEqual(status.level, .gray)
    checkEqual(status.text, "当前输出：Mac mini扬声器")
    check(!status.canRestore, "must not offer to switch away from other output")

    status = SoundBridgeStatus.classify(makeObs(snapshot: makeSnapshot(defaultID: 104, includeProxy: false)))
    checkEqual(status.level, .orange)
    checkEqual(status.text, "虚拟输出待恢复")
    check(status.canRestore)

    status = SoundBridgeStatus.classify(makeObs(snapshot: makeSnapshot(defaultID: 104), appRunning: false))
    checkEqual(status.level, .gray)
    checkEqual(status.text, "SoundBridge 未运行")
    check(status.canRestore, "manual restore can open the App")

    status = SoundBridgeStatus.classify(makeObs(snapshot: makeSnapshot(defaultID: 104, includePhysical: false)))
    checkEqual(status.level, .gray)
    checkEqual(status.text, "电视未连接")
    check(!status.canRestore)

    status = SoundBridgeStatus.classify(makeObs(snapshot: nil, probeSucceeded: false))
    checkEqual(status.level, .red)
    checkEqual(status.text, "读取音频状态失败")

    status = SoundBridgeStatus.classify(makeObs(snapshot: makeSnapshot(defaultID: 104), isRecovering: true))
    checkEqual(status.level, .blue)
    check(!status.canRestore)

    status = SoundBridgeStatus.classify(makeObs(snapshot: makeSnapshot(defaultID: 83), lastOutcome: "other-output-selected"))
    checkEqual(status.level, .gray)
    check(!status.canRestore)
}

// MARK: - WallpaperGuard event-driven tests

func makeWallpaperGuard(reference: String, event: String, auto: Bool = true,
                        readCounter: LockedCounter, killCounter: LockedCounter,
                        snapshots: LockedSnapshots) -> WallpaperGuard {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("mac-guardian-wall-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let logger = FileLogger(url: dir.appendingPathComponent("wallpaper.log"))
    let guardObj = WallpaperGuard(
        logger: logger,
        stateReader: { readCounter.increment(); return event },
        killer: { killCounter.increment(); return (0, "") },
        settleDelay: 0.2,
        reference: WallpaperEventTracker.parse(reference)!,
        onSnapshot: { snapshots.append($0) })
    guardObj.start(autoEnabled: auto)
    _ = guardObj.testHook_snapshot // wait until start() ran on the queue
    return guardObj
}

final class LockedCounter {
    private let lock = NSLock()
    private var value = 0
    func increment() { lock.lock(); value += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}

final class LockedSnapshots {
    private let lock = NSLock()
    private var values: [WallpaperSnapshot] = []
    func append(_ s: WallpaperSnapshot) { lock.lock(); values.append(s); lock.unlock() }
    var last: WallpaperSnapshot? { lock.lock(); defer { lock.unlock() }; return values.last }
}

test("wallpaper guard: unlock candidate confirms new event then kills after settle") {
    let reads = LockedCounter()
    let kills = LockedCounter()
    let snaps = LockedSnapshots()
    let guardObj = makeWallpaperGuard(reference: "2026-12-20 18:00:00",
                                      event: "2026-12-20 18:05:00",
                                      readCounter: reads, killCounter: kills, snapshots: snaps)
    guardObj.testHook_noteCandidate("锁屏解锁")
    Thread.sleep(forTimeInterval: 0.9) // 0.25 debounce + 0.2 settle + margin
    checkEqual(reads.count, 1, "one pmset confirmation per burst")
    checkEqual(kills.count, 1, "one recovery action")
    checkEqual(snaps.last?.lastEvent, "2026-12-20 18:05:00")
    checkEqual(snaps.last?.lastRecoverySucceeded, true)
    checkEqual(snaps.last?.isRecovering, false)

    // Same event again (duplicate notification burst): must not kill again.
    guardObj.testHook_noteCandidate("锁屏解锁")
    Thread.sleep(forTimeInterval: 0.9)
    checkEqual(reads.count, 2, "confirmation re-reads the log")
    checkEqual(kills.count, 1, "duplicate event must not trigger a second recovery")
}

test("wallpaper command: captures stderr and returns promptly") {
    let started = Date()
    let (rc, err) = runCommand("/bin/sh", ["-c", "echo boom >&2; exit 3"])
    checkEqual(rc, 3, "exit code is passed through")
    checkEqual(err, "boom", "stderr is captured")
    check(Date().timeIntervalSince(started) < 2, "must not block on the stderr pipe")
}

test("wallpaper guard: historical event confirms but never kills") {
    let reads = LockedCounter()
    let kills = LockedCounter()
    let snaps = LockedSnapshots()
    let guardObj = makeWallpaperGuard(reference: "2026-12-20 18:00:00",
                                      event: "2026-12-20 17:59:59",
                                      readCounter: reads, killCounter: kills, snapshots: snaps)
    guardObj.testHook_noteCandidate("锁屏解锁")
    Thread.sleep(forTimeInterval: 0.7)
    checkEqual(reads.count, 1)
    checkEqual(kills.count, 0, "event before reference must not trigger")
}

test("wallpaper guard: auto off ignores candidates without reading pmset") {
    let reads = LockedCounter()
    let kills = LockedCounter()
    let snaps = LockedSnapshots()
    let guardObj = makeWallpaperGuard(reference: "2020-01-01 00:00:00",
                                      event: "2020-01-01 00:00:05", auto: false,
                                      readCounter: reads, killCounter: kills, snapshots: snaps)
    guardObj.testHook_noteCandidate("锁屏解锁")
    Thread.sleep(forTimeInterval: 0.6)
    checkEqual(reads.count, 0, "no file/process read while auto is off")
    checkEqual(kills.count, 0)

    // Re-enable now: the earlier event (18:05) is before the new reference.
    guardObj.testHook_setAuto(true)
    guardObj.testHook_noteCandidate("锁屏解锁")
    Thread.sleep(forTimeInterval: 0.7)
    checkEqual(kills.count, 0, "event from before re-enable must not fire late")
}

// MARK: - RecoveryEngine tests

test("engine: healthy tick discovers target and does nothing") {
    let clock = FakeClock(1000)
    let env = FakeEnv()
    env.clock = clock
    let engine = makeEngine(env: env, clock: clock)
    engine.testTick(manual: false)
    let st = engine.testState
    checkEqual(st.lastOutcome, "healthy")
    checkEqual(st.targetPhysicalUID, TV_UID)
    check(st.armed)
    checkEqual(st.lastHealthyAt, 1000)
    check(env.setDefaultCalls.isEmpty)
    check(env.signals.isEmpty)
    checkEqual(engine.testObservation?.hostReady, true)
}

test("engine: legacy state target is migrated") {
    let clock = FakeClock(1000)
    let env = FakeEnv()
    env.clock = clock
    env.legacy = (uid: TV_UID, armed: true)
    let engine = makeEngine(env: env, clock: clock)
    checkEqual(engine.testState.targetPhysicalUID, TV_UID)
    check(engine.testState.armed)
}

test("engine: migration from legacy file seeds target") {
    let clock = FakeClock(1000)
    let env = FakeEnv()
    env.clock = clock
    env.legacy = (TV_UID, true)
    env.audio = makeSnapshot(defaultID: 83) // speaker selected; target must come from legacy
    env.deviceStore = nil
    let engine = makeEngine(env: env, clock: clock)
    checkEqual(engine.testState.targetPhysicalUID, TV_UID)
    engine.testTick(manual: false)
    checkEqual(engine.testState.lastOutcome, "other-output-selected")
}

test("engine: other output (speaker) is never overridden") {
    let clock = FakeClock(1000)
    let env = FakeEnv()
    env.clock = clock
    env.audio = makeSnapshot(defaultID: 83)
    let engine = makeEngine(env: env, clock: clock)
    engine.testTick(manual: false)
    checkEqual(engine.testState.lastOutcome, "other-output-selected")
    check(env.setDefaultCalls.isEmpty)
    check(env.signals.isEmpty)
    check(env.openCalls.isEmpty)
    // Even a manual tick must not switch away from speakers.
    env.signals.removeAll()
    engine.testTick(manual: true)
    checkEqual(engine.testState.lastOutcome, "other-output-selected")
    check(env.setDefaultCalls.isEmpty)
    check(env.signals.isEmpty)
}

test("engine: default fell back to TV, host ready -> switches back to proxy") {
    let clock = FakeClock(1000)
    let env = FakeEnv()
    env.clock = clock
    env.audio = makeSnapshot(defaultID: 89)
    let engine = makeEngine(env: env, clock: clock)
    engine.testTick(manual: false)
    checkEqual(env.setDefaultCalls, [104])
    checkEqual(engine.testState.lastOutcome, "restored-default")
    checkEqual(engine.testState.lastHealthyAt, 1000)
    // Following tick now sees proxy default and healthy.
    engine.testTick(manual: false)
    checkEqual(engine.testState.lastOutcome, "healthy")
}

test("engine: switch back failure is reported") {
    let clock = FakeClock(1000)
    let env = FakeEnv()
    env.clock = clock
    env.audio = makeSnapshot(defaultID: 89)
    env.setDefaultResult = false
    let engine = makeEngine(env: env, clock: clock)
    engine.testTick(manual: false)
    checkEqual(env.setDefaultCalls, [104])
    checkEqual(engine.testState.lastOutcome, "restore-default-failed")
}

test("engine: app not running in auto mode never opens it or touches host") {
    let clock = FakeClock(1000)
    let env = FakeEnv()
    env.clock = clock
    env.processes = [:]
    env.alive = []
    let engine = makeEngine(env: env, clock: clock)
    engine.testTick(manual: false)
    checkEqual(engine.testState.lastOutcome, "app-not-running")
    check(env.signals.isEmpty)
    check(env.openCalls.isEmpty)
    checkEqual(SoundBridgeStatus.classify(engine.testObservation).text, "SoundBridge 未运行")
}

test("engine: HDMI physical absent -> hdmi-absent, no action") {
    let clock = FakeClock(1000)
    let env = FakeEnv()
    env.clock = clock
    env.audio = makeSnapshot(defaultID: 104, includePhysical: false, includeProxy: false)
    let engine = makeEngine(env: env, clock: clock)
    engine.testTick(manual: false)
    checkEqual(engine.testState.lastOutcome, "hdmi-absent")
    check(env.signals.isEmpty)
    check(env.openCalls.isEmpty)
}

test("engine: probe failure -> probe-failed, no process killed") {
    let clock = FakeClock(1000)
    let env = FakeEnv()
    env.clock = clock
    env.probeError = CoreAudioError.propertyReadFailed(-1)
    let engine = makeEngine(env: env, clock: clock)
    engine.testTick(manual: false)
    checkEqual(engine.testState.lastOutcome, "probe-failed")
    check(env.signals.isEmpty)
    check(env.openCalls.isEmpty)
    checkEqual(engine.testObservation?.probeSucceeded, false)
    checkEqual(SoundBridgeStatus.classify(engine.testObservation).level, .red)
}

test("engine: auto host-unhealthy waits grace then restarts host") {
    let clock = FakeClock(1000)
    let env = FakeEnv()
    env.clock = clock
    env.deviceStore = DeviceStatePayload(lifecycle: Lifecycle(updatedAt: 900, outcome: "error", detail: "x"),
                                         activeDeviceUID: TV_UID, managedProxyUID: nil, systemDefaultOutputUID: nil)
    let engine = makeEngine(env: env, clock: clock)

    engine.testTick(manual: false)
    checkEqual(engine.testState.lastOutcome, "host-unhealthy-grace")
    check(env.signals.isEmpty, "no action at grace start")
    checkEqual(engine.testState.unhealthySince, 1000)

    clock.t = 1005
    engine.testTick(manual: false)
    checkEqual(engine.testState.lastOutcome, "host-unhealthy-grace")
    check(env.signals.isEmpty, "still inside grace")

    clock.t = 1010
    engine.testTick(manual: false)
    checkEqual(engine.testState.lastOutcome, "restart-host-requested")
    check(env.signals.count == 1 && env.signals[0].pid == 500 && env.signals[0].sig == SIGTERM, "host got SIGTERM")
    checkEqual(engine.testState.hostRestartTimes.count, 1)
    checkEqual(engine.testState.lastActionKind, "restart-host")
}

test("engine: manual tick skips the unhealthy grace") {
    let clock = FakeClock(1000)
    let env = FakeEnv()
    env.clock = clock
    env.deviceStore = DeviceStatePayload(lifecycle: Lifecycle(updatedAt: 900, outcome: "error", detail: "x"),
                                         activeDeviceUID: TV_UID, managedProxyUID: nil, systemDefaultOutputUID: nil)
    // Host ignores SIGTERM to also exercise the SIGKILL escalation path.
    env.signalBehavior = { pid, sig in
        if pid == 500 && sig == SIGKILL {
            env.alive.remove(500)
            env.processes["SoundBridgeHost"] = []
        }
    }
    let engine = makeEngine(env: env, clock: clock)
    engine.testTick(manual: true)
    checkEqual(engine.testState.lastOutcome, "restart-host-requested")
    check(env.signals.contains { $0.pid == 500 && $0.sig == SIGTERM }, "SIGTERM sent")
    check(env.signals.contains { $0.pid == 500 && $0.sig == SIGKILL }, "SIGKILL escalation after 2 s")
    check(clock.t >= 1002.0, "waited for SIGTERM grace")
}

test("engine: cooldown blocks a second action") {
    let clock = FakeClock(1000)
    let env = FakeEnv()
    env.clock = clock
    env.deviceStore = DeviceStatePayload(lifecycle: Lifecycle(updatedAt: 900, outcome: "error", detail: "x"),
                                         activeDeviceUID: TV_UID, managedProxyUID: nil, systemDefaultOutputUID: nil)
    let engine = makeEngine(env: env, clock: clock)
    engine.testTick(manual: true) // immediate host restart at t=1000
    checkEqual(engine.testState.lastOutcome, "restart-host-requested")
    // Supervisor relaunches a new host immediately; still unhealthy.
    env.processes["SoundBridgeHost"] = [501]
    env.alive.insert(501)
    clock.t = 1005
    engine.testTick(manual: true)
    checkEqual(engine.testState.lastOutcome, "recovery-cooldown")
    checkEqual(env.signals.filter { $0.pid == 501 }.count, 0)
}

test("engine: 3 host restarts escalate to an App restart") {
    let clock = FakeClock(1000)
    let env = FakeEnv()
    env.clock = clock
    env.deviceStore = DeviceStatePayload(lifecycle: Lifecycle(updatedAt: 900, outcome: "error", detail: "x"),
                                         activeDeviceUID: TV_UID, managedProxyUID: nil, systemDefaultOutputUID: nil)
    let engine = makeEngine(env: env, clock: clock)

    func cycle(hostPid: Int, at time: Double) {
        clock.t = time
        engine.testTick(manual: false)      // starts grace
        clock.t = time + 10
        engine.testTick(manual: false)      // acts
        _ = hostPid
    }
    cycle(hostPid: 500, at: 1000)
    checkEqual(engine.testState.hostRestartTimes.count, 1)
    env.processes["SoundBridgeHost"] = [501]; env.alive.insert(501)

    cycle(hostPid: 501, at: 1025)
    checkEqual(engine.testState.hostRestartTimes.count, 2)
    env.processes["SoundBridgeHost"] = [502]; env.alive.insert(502)

    cycle(hostPid: 502, at: 1050)
    checkEqual(engine.testState.hostRestartTimes.count, 3)
    env.processes["SoundBridgeHost"] = [503]; env.alive.insert(503)

    clock.t = 1075
    engine.testTick(manual: false) // sets unhealthySince = 1075
    clock.t = 1085
    engine.testTick(manual: false) // third host restart time reached -> restart app
    let st = engine.testState
    checkEqual(st.lastOutcome, "restart-app-requested")
    checkEqual(st.lastActionKind, "restart-app")
    checkEqual(st.appRestartTimes.count, 1)
    checkEqual(st.hostRestartTimes.count, 0)
    checkEqual(env.openCalls, [SoundBridgeConstants.appPath])
    check(env.signals.contains { $0.pid == 700 && $0.sig == SIGTERM }, "App got SIGTERM")
}

test("engine: auto waits for host relaunch after proxy disappears") {
    let clock = FakeClock(1000)
    let env = FakeEnv()
    env.clock = clock
    env.audio = makeSnapshot(defaultID: 104, includeProxy: false)
    env.processes["SoundBridgeHost"] = []
    env.alive.remove(500)
    let engine = makeEngine(env: env, clock: clock)

    engine.testTick(manual: false)
    checkEqual(engine.testState.lastOutcome, "waiting-for-host-relaunch")
    checkEqual(engine.testState.missingProxySince, 1000)
    check(env.openCalls.isEmpty, "no app restart during missing-host grace")

    clock.t = 1005
    engine.testTick(manual: false)
    checkEqual(engine.testState.lastOutcome, "waiting-for-host-relaunch")
    check(env.openCalls.isEmpty)

    clock.t = 1008
    engine.testTick(manual: false)
    checkEqual(engine.testState.lastOutcome, "restart-app-requested")
    checkEqual(env.openCalls.count, 1)
    checkEqual(engine.testState.appRestartTimes.count, 1)
}

test("engine: proxy missing with host running restarts host, then honors cooldown") {
    let clock = FakeClock(1000)
    let env = FakeEnv()
    env.clock = clock
    env.audio = makeSnapshot(defaultID: 89, includeProxy: false)
    let engine = makeEngine(env: env, clock: clock)
    // Old logic kills the stuck Host as soon as the proxy disappears.
    engine.testTick(manual: false)
    checkEqual(engine.testState.lastOutcome, "restart-host-requested")
    check(env.signals.contains { $0.pid == 500 && $0.sig == SIGTERM })
    checkEqual(engine.testState.hostRestartTimes.count, 1)

    // Supervisor relaunches a Host, but the proxy is still missing.
    env.processes["SoundBridgeHost"] = [501]
    env.alive.insert(501)
    clock.t = 1005
    engine.testTick(manual: false)
    checkEqual(engine.testState.lastOutcome, "recovery-cooldown")
    checkEqual(env.signals.filter { $0.pid == 501 }.count, 0)

    clock.t = 1015
    engine.testTick(manual: false)
    checkEqual(engine.testState.lastOutcome, "restart-host-requested")
    check(env.signals.contains { $0.pid == 501 && $0.sig == SIGTERM })
    checkEqual(engine.testState.hostRestartTimes.count, 2)
}

test("engine: manual proxy missing skips 8 s missing-host grace") {
    let clock = FakeClock(1000)
    let env = FakeEnv()
    env.clock = clock
    env.audio = makeSnapshot(defaultID: 89, includeProxy: false)
    env.processes["SoundBridgeHost"] = []
    env.alive.remove(500)
    let engine = makeEngine(env: env, clock: clock)
    engine.testTick(manual: true)
    checkEqual(engine.testState.lastOutcome, "restart-app-requested")
    checkEqual(env.openCalls.count, 1)
}

test("engine: suspended after too many app restarts") {
    let clock = FakeClock(1000)
    let env = FakeEnv()
    env.clock = clock
    env.deviceStore = DeviceStatePayload(lifecycle: Lifecycle(updatedAt: 900, outcome: "error", detail: "x"),
                                         activeDeviceUID: TV_UID, managedProxyUID: nil, systemDefaultOutputUID: nil)
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("mac-guardian-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let stateURL = dir.appendingPathComponent("state.json")
    var seed = RecoveryState()
    seed.version = 1
    seed.armed = true
    seed.targetPhysicalUID = TV_UID
    seed.lastActionAt = 0
    seed.hostRestartTimes = [950, 960, 970]
    seed.appRestartTimes = [900, 910, 920]
    seed.lastOutcome = "restart-app-requested"
    let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
    try! encoder.encode(seed).write(to: stateURL)
    let engine = makeEngine(env: env, clock: clock, stateURL: stateURL)
    engine.testTick(manual: true)
    checkEqual(engine.testState.lastOutcome, "recovery-suspended")
    check(env.signals.isEmpty)
    check(env.openCalls.isEmpty)
}

test("engine: manual recovery opens SoundBridge then reaches healthy") {
    let clock = FakeClock(1000)
    let env = FakeEnv()
    env.clock = clock
    env.processes = [:]
    env.alive = []
    env.audio = makeSnapshot(defaultID: 89, includeProxy: false)
    env.autoFreshLifecycle = true
    env.deviceStore = nil
    env.openBehavior = {
        env.processes["SoundBridgeApp"] = [800]
        env.processes["SoundBridgeHost"] = [801]
        env.alive.formUnion([800, 801])
        env.audio = makeSnapshot(defaultID: 104)
    }
    let engine = makeEngine(env: env, clock: clock)
    engine.testRunManual()
    checkEqual(env.openCalls, [SoundBridgeConstants.appPath])
    checkEqual(engine.testState.lastOutcome, "healthy")
    checkEqual(engine.testState.lastHealthyAt, clock.t)
    checkEqual(engine.testObservation?.isRecovering, false)
}

test("engine: manual open still refuses to switch away from speakers") {
    let clock = FakeClock(1000)
    let env = FakeEnv()
    env.clock = clock
    env.processes = [:]
    env.alive = []
    env.audio = makeSnapshot(defaultID: 83, includePhysical: true, includeProxy: false)
    env.autoFreshLifecycle = true
    env.openBehavior = {
        env.processes["SoundBridgeApp"] = [800]
        env.processes["SoundBridgeHost"] = [801]
        env.alive.formUnion([800, 801])
        env.audio = makeSnapshot(defaultID: 83)
    }
    let engine = makeEngine(env: env, clock: clock)
    engine.testRunManual()
    checkEqual(env.openCalls, [SoundBridgeConstants.appPath], "opened the App because it was not running")
    checkEqual(engine.testState.lastOutcome, "other-output-selected")
    check(env.setDefaultCalls.isEmpty, "did not switch output")
}

test("engine: manual open failure reports app-not-running") {
    let clock = FakeClock(1000)
    let env = FakeEnv()
    env.clock = clock
    env.processes = [:]
    env.alive = []
    env.openResult = false
    let engine = makeEngine(env: env, clock: clock)
    engine.testRunManual()
    checkEqual(engine.testState.lastOutcome, "app-not-running")
    checkEqual(env.openCalls.count, 1)
    checkEqual(engine.testObservation?.isRecovering, false)
}

test("engine: healthy ticks do not rewrite the state file") {
    let clock = FakeClock(1000)
    let env = FakeEnv()
    env.clock = clock
    env.autoFreshLifecycle = true
    let engine = makeEngine(env: env, clock: clock)
    engine.testTick(manual: false)
    let afterFirst = engine.testSaveCount
    check(afterFirst >= 1, "meaningful state is persisted once")
    clock.t = 1002
    engine.testTick(manual: false)
    clock.t = 1004
    engine.testTick(manual: false)
    checkEqual(engine.testSaveCount, afterFirst, "heartbeat-only ticks must not rewrite state")

    // A real outcome change is still persisted immediately.
    env.autoFreshLifecycle = false
    env.deviceStore = DeviceStatePayload(lifecycle: Lifecycle(updatedAt: 900, outcome: "error", detail: "x"),
                                         activeDeviceUID: TV_UID, managedProxyUID: nil, systemDefaultOutputUID: nil)
    clock.t = 1006
    engine.testTick(manual: false)
    checkEqual(engine.testState.lastOutcome, "host-unhealthy-grace")
    check(engine.testSaveCount > afterFirst, "outcome change persisted immediately")
}

test("engine: healthy state persisted again only after heartbeat interval") {
    let clock = FakeClock(1000)
    let env = FakeEnv()
    env.clock = clock
    env.autoFreshLifecycle = true
    let engine = makeEngine(env: env, clock: clock)
    engine.testTick(manual: false)
    let base = engine.testSaveCount
    clock.t = 1299
    engine.testTick(manual: false)
    checkEqual(engine.testSaveCount, base, "under 300 s: no rewrite")
    clock.t = 1300
    engine.testTick(manual: false)
    checkEqual(engine.testSaveCount, base + 1, "300 s heartbeat persisted")
}

test("engine: identical observation is not pushed repeatedly") {
    let clock = FakeClock(1000)
    let env = FakeEnv()
    env.clock = clock
    env.autoFreshLifecycle = true
    let observations = NSMutableArray()
    let engine = makeEngine(env: env, clock: clock, observations: observations)
    engine.testRefresh()
    engine.testRefresh()
    checkEqual(observations.count, 1, "second identical refresh must not publish")
    checkEqual(engine.testObservation?.hostReady, true)
}

test("engine: state persists across restarts") {
    let clock = FakeClock(1000)
    let env = FakeEnv()
    env.clock = clock
    env.deviceStore = DeviceStatePayload(lifecycle: Lifecycle(updatedAt: 900, outcome: "error", detail: "x"),
                                         activeDeviceUID: TV_UID, managedProxyUID: nil, systemDefaultOutputUID: nil)
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("mac-guardian-tests-\(UUID().uuidString)", isDirectory: true)
    let stateURL = dir.appendingPathComponent("state.json")
    let engine1 = makeEngine(env: env, clock: clock, stateURL: stateURL)
    engine1.testTick(manual: true)
    checkEqual(engine1.testState.lastOutcome, "restart-host-requested")
    env.legacy = nil
    env.processes["SoundBridgeHost"] = []
    let engine2 = makeEngine(env: env, clock: clock, stateURL: stateURL)
    checkEqual(engine2.testState.lastOutcome, "restart-host-requested")
    checkEqual(engine2.testState.hostRestartTimes.count, 1)
    checkEqual(engine2.testState.targetPhysicalUID, TV_UID)
}

print("\n\(passed) checks passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
