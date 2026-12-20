import SwiftUI
import AppKit

struct PopoverView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let wallpaperStatus = WallpaperStatus.classify(model.wallpaper)
        let soundBridgeStatus = SoundBridgeStatus.classify(model.soundBridge)
        VStack(spacing: 0) {
            FeatureRow(icon: "photo.on.rectangle",
                       title: "壁纸",
                       status: wallpaperStatus,
                       autoOn: Binding(get: { model.autoWallpaper },
                                       set: { model.setAutoWallpaper($0) }),
                       autoDisabled: model.safeMode,
                       isRecovering: model.wallpaper.isRecovering,
                       onRestore: { model.restoreWallpaper() })
            Divider().opacity(0.5)
            FeatureRow(icon: "speaker.wave.2.fill",
                       title: "SoundBridge",
                       status: soundBridgeStatus,
                       isRecovering: model.soundBridge?.isRecovering ?? false,
                       onRestore: { model.restoreSoundBridge() })
            Divider().opacity(0.5)
            HStack(spacing: 10) {
                Toggle("登录自启", isOn: Binding(get: { model.loginItemEnabled },
                                            set: { model.setLoginItem($0) }))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.system(size: 11))
                if let message = model.loginItemMessage {
                    Text(message)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 8)
                Button("退出") { NSApp.terminate(nil) }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .help("退出后自动恢复也会停止")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .frame(width: 316)
    }
}

private struct FeatureRow: View {
    let icon: String
    let title: String
    let status: FeatureStatus
    var autoOn: Binding<Bool>? = nil
    var autoDisabled: Bool = false
    let isRecovering: Bool
    let onRestore: () -> Void

    private var tint: Color {
        switch status.level {
        case .green: return .green
        case .orange: return .orange
        case .gray: return .secondary
        case .red: return .red
        case .blue: return .blue
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            ZStack {
                Circle()
                    .fill(tint.opacity(0.16))
                    .frame(width: 30, height: 30)
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text(status.text)
                    .font(.system(size: 11))
                    .foregroundStyle(status.level == .red ? Color.red.opacity(0.9) : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .help(status.detail)
            Spacer(minLength: 4)
            Button(action: onRestore) {
                if isRecovering {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 24, height: 24)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 24, height: 24)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .disabled(!status.canRestore || isRecovering)
            .opacity(status.canRestore || isRecovering ? 1 : 0.3)
            .help("立即恢复")

            if let autoOn {
                Toggle(isOn: autoOn) {
                    Text("自动")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .disabled(autoDisabled)
                .help("自动恢复")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}
