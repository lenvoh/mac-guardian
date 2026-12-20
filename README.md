# Mac 守护精灵（MacGuardian）

一个常驻菜单栏的原生 macOS 小工具，把两项常见故障恢复集中在一处：

1. **壁纸恢复**：从锁屏/休眠返回后显示器重新点亮，但桌面壁纸没有重绘时，等待 6 秒后执行 `killall WindowManager` 让系统重新加载壁纸。
2. **SoundBridge 音频输出恢复**：当默认输出意外回退到物理 HDMI，或虚拟输出代理消失时，把默认输出切回 SoundBridge 虚拟设备。

应用为 `LSUIElement`（不显示 Dock 图标），空闲时几乎不占用 CPU，不依赖 Python 或外部脚本。

## 功能行为

### 壁纸恢复（事件驱动，默认开启）

- **没有任何轮询定时器**。只在以下事件发生时判断：锁屏解锁、屏幕唤醒、系统唤醒、显示器重配。
- 收到事件后先去抖合并，再运行一次 `pmset -g log` 确认出现了新的 `Display is turned on` 记录；确认后等待 6 秒，再执行 `killall WindowManager`。
- 启动时刻作为时间基准：只有晚于启动时刻的新点亮事件才会触发，不会因为读取历史日志而误触发。
- 面板里可关闭自动恢复；关闭后不再读取 `pmset`，仍可点「恢复」手动触发（立即执行）。

### SoundBridge 恢复（完全手动，无后台检测）

- **没有后台定时器，也不做周期检测**。仅在应用启动、打开面板、点击「恢复」时读取一次当前状态。
- 手动恢复规则：
  - SoundBridge 未运行时，先打开 App 再恢复；
  - 当前默认输出是内置扬声器、耳机等其它设备时，**不会切走**（只报告状态）；
  - 当前默认输出回退到物理 HDMI 或代理缺失时，结束 Host 让 App 重新拉起，必要时重启 App；
  - 单次恢复最多观察 25 秒，多次失败重启 App 受冷却与次数上限约束。

### 界面

- 菜单栏单图标：盾牌 + 右侧上下两个状态点（上 = 壁纸，下 = SoundBridge），颜色表示绿/橙/灰/红/蓝。
- 点击弹出面板：每行显示状态与「恢复」按钮，底部有「登录自启」开关与「退出」。
- 图标按「状态等级 + 浅色/深色外观」缓存，只在状态或外观变化时重绘。

## 构建与测试

要求 macOS 14+，已安装 Xcode Command Line Tools（`swiftc`）。

```sh
./build.sh        # 生成 dist/Mac 守护精灵.app（ad-hoc 签名）
./test.sh         # 编译并运行单元测试
```

安装到 `/Applications` 后，在面板中打开「登录自启」，之后登录时自动启动。

## 本地数据位置

| 内容 | 路径 |
|---|---|
| 壁纸日志 | `~/Library/Logs/MacGuardian/wallpaper.log` |
| SoundBridge 日志 | `~/Library/Logs/MacGuardian/soundbridge.log` |
| SoundBridge 状态 | `~/Library/Application Support/MacGuardian/soundbridge-state.json` |
| 偏好设置 | `UserDefaults` 域 `local.mac-guardian` |

日志按 512KB 滚动；状态文件只在实质字段变化时写入。

## 开发参数

- `--no-auto`：本次启动临时关闭自动恢复（不改持久化偏好），用于只读调试。
- `--show-panel`：启动后自动展开面板，便于截图。

## 目录结构

```
Sources/
  AppDelegate.swift / AppModel.swift / main.swift
  StatusItemController.swift / PopoverView.swift
  Settings.swift / AppLog.swift / LoginItemManager.swift
  Model/StatusModel.swift
  Wallpaper/WallpaperGuard.swift / WallpaperEventTracker.swift
  SoundBridge/CoreAudio.swift / ProcessList.swift
             SoundBridgeTypes.swift / SoundBridgeEnvironment.swift / RecoveryEngine.swift
Tests/main.swift        # 状态机、事件去重、UID 解析等单元测试
Tools/make-icon.swift   # 生成 Resources/AppIcon.icns
Resources/Info.plist
```
