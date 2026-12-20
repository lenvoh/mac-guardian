import Foundation

enum SoundBridgeConstants {
    static let heartbeatMaxAge: Double = 15.0
    static let unhealthyGrace: Double = 10.0
    static let missingHostGrace: Double = 8.0
    static let hostRestartCooldown: Double = 15.0
    static let maxHostRestarts = 3
    static let hostRestartWindow: Double = 180.0
    static let appRestartWindow: Double = 600.0
    static let maxAppRestarts = 3
    static let proxySuffix = "-soundbridge"
    static let appPath = "/Applications/SoundBridge.app"
    static let appProcessName = "SoundBridgeApp"
    static let hostProcessName = "SoundBridgeHost"
}

enum Outcome: String {
    case healthy
    case restoredDefault = "restored-default"
    case restartHostRequested = "restart-host-requested"
    case restartAppRequested = "restart-app-requested"
    case hostUnhealthyGrace = "host-unhealthy-grace"
    case recoveryCooldown = "recovery-cooldown"
    case waitingForHostRelaunch = "waiting-for-host-relaunch"
    case restoreDefaultFailed = "restore-default-failed"
    case otherOutputSelected = "other-output-selected"
    case hdmiAbsent = "hdmi-absent"
    case appNotRunning = "app-not-running"
    case disarmed
    case recoverySuspended = "recovery-suspended"
    case probeFailed = "probe-failed"
}

let outcomeTextMap: [String: String] = [
    "healthy": "健康：虚拟输出在线，且是系统默认输出",
    "restored-default": "已把默认输出切回 SoundBridge 虚拟设备",
    "restart-host-requested": "已结束卡住的 Host，等待 SoundBridge App 自动重启它",
    "restart-app-requested": "已重启 SoundBridge App，等待 Host 和虚拟设备重建",
    "host-unhealthy-grace": "Host 尚未就绪，仍在等待",
    "missing-proxy-waiting": "虚拟输出缺失，正在等待恢复",
    "recovery-cooldown": "恢复操作已执行，等待其生效",
    "waiting-for-host-relaunch": "等待 SoundBridge App 重新拉起 Host",
    "restore-default-failed": "切换默认输出失败，请重试或检查系统设置",
    "other-output-selected": "当前默认输出是其它设备（例如 Mac mini 扬声器），未改动",
    "hdmi-absent": "未检测到 HDMI 物理输出（电视可能关闭或未连接）",
    "app-not-running": "SoundBridge App 未运行",
    "disarmed": "尚未确定要修复的 HDMI 输出，未执行操作",
    "recovery-suspended": "短时间内多次恢复仍未成功，已暂停自动操作",
    "probe-failed": "读取 CoreAudio 状态失败",
]

func outcomeText(_ outcome: String?) -> String {
    guard let outcome else { return "未知" }
    return outcomeTextMap[outcome] ?? outcome
}

func disarmUID(_ uid: String) -> String {
    if uid.hasSuffix(SoundBridgeConstants.proxySuffix) {
        return String(uid.dropLast(SoundBridgeConstants.proxySuffix.count))
    }
    return uid
}

struct Lifecycle: Equatable {
    let updatedAt: Double
    let outcome: String
    let detail: String?
}

/// The parts of SoundBridge's own `device-state.json` this app reads.
struct DeviceStatePayload: Equatable {
    let lifecycle: Lifecycle?
    let activeDeviceUID: String?
    let managedProxyUID: String?
    let systemDefaultOutputUID: String?
}

func loadDeviceState(at url: URL) -> DeviceStatePayload? {
    guard let data = try? Data(contentsOf: url),
          let object = try? JSONSerialization.jsonObject(with: data),
          let payload = object as? [String: Any] else { return nil }
    var lifecycle: Lifecycle?
    if let rawLifecycle = payload["lifecycle"] as? [String: Any],
       let updatedAt = (rawLifecycle["updatedAt"] as? NSNumber)?.doubleValue {
        lifecycle = Lifecycle(updatedAt: updatedAt,
                              outcome: rawLifecycle["outcome"] as? String ?? "",
                              detail: rawLifecycle["detail"] as? String)
    }
    func nonEmptyString(_ key: String) -> String? {
        if let value = payload[key] as? String, !value.isEmpty { return value }
        return nil
    }
    return DeviceStatePayload(
        lifecycle: lifecycle,
        activeDeviceUID: nonEmptyString("activeDeviceUID"),
        managedProxyUID: nonEmptyString("managedProxyUID"),
        systemDefaultOutputUID: nonEmptyString("systemDefaultOutputUID"))
}

/// Target discovery order ported from `watchdog.py`:
/// 1. default output is the SoundBridge proxy -> strip the suffix;
/// 2. SoundBridge device-state `activeDeviceUID` then `managedProxyUID`;
/// 3. legacy watchdog `state.json`'s `targetPhysicalUID` (migration only).
func discoverTargetPhysicalUID(defaultUID: String?,
                              deviceState: DeviceStatePayload?,
                              legacyTargetUID: String?) -> String? {
    if let defaultUID, defaultUID.hasSuffix(SoundBridgeConstants.proxySuffix) {
        return disarmUID(defaultUID)
    }
    if let active = deviceState?.activeDeviceUID, !active.isEmpty {
        return disarmUID(active)
    }
    if let managed = deviceState?.managedProxyUID, !managed.isEmpty {
        return disarmUID(managed)
    }
    if let legacy = legacyTargetUID, !legacy.isEmpty {
        return disarmUID(legacy)
    }
    return nil
}

func heartbeatFresh(_ lifecycle: Lifecycle?, now: Double) -> Bool {
    guard let lifecycle else { return false }
    return now - lifecycle.updatedAt <= SoundBridgeConstants.heartbeatMaxAge
}

func isHostReady(hostPids: [Int], lifecycle: Lifecycle?, now: Double) -> Bool {
    !hostPids.isEmpty && heartbeatFresh(lifecycle, now: now) && lifecycle?.outcome == "ready"
}

/// Snapshot the UI needs, produced by the recovery engine on every tick/refresh.
struct SoundBridgeObservation: Equatable {
    var probeSucceeded: Bool = false
    var snapshot: AudioSnapshot?
    var appRunning: Bool = false
    var hostPids: [Int] = []
    var hostReady: Bool = false
    var lifecycle: Lifecycle?
    var targetPhysicalUID: String?
    var targetArmed: Bool = false
    var lastOutcome: String?
    var lastHealthyAt: Double?
    var isRecovering: Bool = false
    var recoveringDetail: String?
}

struct RecoveryState: Codable {
    var version: Int = 1
    var armed: Bool = false
    var targetPhysicalUID: String?
    var lastOutcome: String?
    var lastHealthyAt: Double?
    var lastActionAt: Double = 0
    var lastActionKind: String?
    var unhealthySince: Double?
    var missingProxySince: Double?
    var hostRestartTimes: [Double] = []
    var appRestartTimes: [Double] = []

    mutating func markHealthy(now: Double, detail: String, log: (String) -> Void) {
        let previous = lastOutcome
        if previous != nil && previous != Outcome.healthy.rawValue && previous != "awaiting-first-check" {
            log("已恢复健康：\(detail)")
        }
        lastOutcome = Outcome.healthy.rawValue
        lastHealthyAt = now
        unhealthySince = nil
        missingProxySince = nil
        hostRestartTimes = []
        appRestartTimes = []
    }
}
