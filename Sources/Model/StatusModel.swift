import Foundation

/// Severity shown by the status item icon and status card.
enum StatusLevel: String, Equatable {
    case green   // healthy / guarding
    case orange  // needs attention, recoverable by the user
    case gray    // not acting: disabled by user, app not running, other output...
    case red     // recovery or probe failed
    case blue    // recovery in progress
}

/// Pure presentation of one feature's state. No AppKit/SwiftUI dependency so
/// it can be unit-tested.
struct FeatureStatus: Equatable {
    let level: StatusLevel
    let text: String
    let detail: String
    let canRestore: Bool
}

enum SoundBridgeStatus {
    static func classify(_ obs: SoundBridgeObservation?) -> FeatureStatus {
        guard let obs = obs else {
            return FeatureStatus(level: .gray, text: "正在读取…", detail: "正在读取 SoundBridge 状态", canRestore: false)
        }
        if obs.isRecovering {
            return FeatureStatus(level: .blue, text: "正在恢复…", detail: obs.recoveringDetail ?? "正在恢复 SoundBridge 输出", canRestore: false)
        }
        if !obs.probeSucceeded {
            return FeatureStatus(level: .red, text: "读取音频状态失败", detail: "读取 CoreAudio 状态失败", canRestore: true)
        }
        guard let snap = obs.snapshot else {
            return FeatureStatus(level: .red, text: "读取音频状态失败", detail: "读取 CoreAudio 状态失败", canRestore: true)
        }
        let target = obs.targetPhysicalUID ?? ""
        let proxyUID = target + SoundBridgeConstants.proxySuffix
        let defaultDevice = snap.device(id: snap.defaultOutputID)
        let defaultUID = defaultDevice?.uid
        let defaultName = defaultDevice?.name ?? "未知设备"

        if target.isEmpty || obs.targetArmed == false {
            return FeatureStatus(level: .gray, text: "待确定输出目标", detail: "尚未确定要修复的 HDMI 输出", canRestore: false)
        }
        if !obs.appRunning {
            return FeatureStatus(level: .gray, text: "SoundBridge 未运行", detail: "SoundBridge 未运行；点按可打开并恢复", canRestore: true)
        }
        if snap.device(uid: target) == nil {
            return FeatureStatus(level: .gray, text: "电视未连接", detail: "未检测到 \(target) 的 HDMI 物理输出（电视可能关闭或未连接）", canRestore: false)
        }
        let proxy = snap.device(uid: proxyUID)
        if proxy == nil {
            return FeatureStatus(level: .orange, text: "虚拟输出待恢复", detail: "SoundBridge 虚拟输出消失，HDMI 物理输出仍在", canRestore: true)
        }
        if defaultUID == target {
            return FeatureStatus(level: .orange, text: "输出已回退到电视", detail: "默认输出回退到物理 HDMI（\(defaultName)），代理在线", canRestore: true)
        }
        if defaultUID == proxyUID {
            if obs.hostReady {
                return FeatureStatus(level: .green, text: "虚拟输出正常", detail: "默认输出：\(defaultName)（Host 就绪）", canRestore: true)
            }
            return FeatureStatus(level: .orange, text: "Host 未就绪", detail: "虚拟输出仍是默认输出，但 Host 心跳过期或未就绪", canRestore: true)
        }
        if obs.lastOutcome == Outcome.recoverySuspended.rawValue || obs.lastOutcome == Outcome.recoveryCooldown.rawValue {
            return FeatureStatus(level: .orange, text: "多次恢复未成功", detail: "\(outcomeText(obs.lastOutcome))；当前默认输出：\(defaultName)", canRestore: true)
        }
        // Another output (built-in speakers, headphones, ...) is the user's choice.
        return FeatureStatus(level: .gray, text: "当前输出：\(defaultName)", detail: "当前默认输出为其它设备（\(defaultName)），未改动", canRestore: false)
    }
}

enum WallpaperStatus {
    static func classify(_ s: WallpaperSnapshot) -> FeatureStatus {
        if s.isRecovering {
            return FeatureStatus(level: .blue, text: "正在恢复…",
                                 detail: s.recoveringDetail ?? "正在恢复壁纸", canRestore: false)
        }
        if !s.autoEnabled {
            return FeatureStatus(level: .gray, text: "自动恢复已关闭",
                                 detail: "自动守护已关闭；可手动恢复", canRestore: true)
        }
        if s.lastRecoverySucceeded == false {
            return FeatureStatus(level: .red, text: "恢复失败",
                                 detail: s.lastError.map { "重启窗口管理器失败：\($0)" } ?? "重启窗口管理器失败",
                                 canRestore: true)
        }
        if let at = s.lastRecoveryAt, s.lastRecoverySucceeded == true {
            return FeatureStatus(level: .green, text: "自动守护中 · 上次 \(clockText(at))",
                                 detail: "自动守护中；最近一次恢复 \(clockText(at))（仅表示已重启窗口管理器）",
                                 canRestore: true)
        }
        return FeatureStatus(level: .green, text: "自动守护中",
                             detail: "自动守护中；从锁屏返回或屏幕唤醒后 6 秒重启窗口管理器", canRestore: true)
    }

    private static func clockText(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss"
        return f.string(from: date)
    }
}
