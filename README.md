# Mac 守护精灵（MacGuardian）

![Mac 守护精灵使用说明](docs/overview.png)

一个常驻菜单栏的原生 macOS 小工具，把两项常见但烦人的故障恢复集中在一处：

- **壁纸恢复**：从锁屏或休眠返回后，显示器重新点亮但桌面壁纸没有重绘（变白 / 空白）时，自动让系统重新加载壁纸。
- **SoundBridge 输出恢复**：当系统默认音频输出意外回退到物理 HDMI、或虚拟输出代理消失时，一键把默认输出切回 SoundBridge。

应用为 `LSUIElement`（不显示 Dock 图标），使用 Swift 原生实现，不依赖 Python 或外部脚本。

## 下载使用

1. 打开 [Releases](https://github.com/lenvoh/mac-guardian/releases/latest)，下载 `MacGuardian-*-macOS.zip`。
2. 解压后把 **Mac 守护精灵.app** 拖进「应用程序」文件夹。
3. 双击打开。由于应用未做 Apple 公证，首次打开如提示“无法验证开发者”，请在 Finder 中**右键 → 打开**（或执行 `xattr -dr com.apple.quarantine "/Applications/Mac 守护精灵.app"`）。
4. 在菜单栏找到盾牌图标，点开后打开「登录自启」开关即可。

系统要求：macOS 14 及以上，支持 Apple Silicon 与 Intel（通用二进制）。

> **SoundBridge 相关功能**需要本机同时使用 SoundBridge（音频虚拟输出应用）；只关心壁纸恢复的话可以单独使用，SoundBridge 那一行不影响其它功能。

## 使用场景

### 1. 锁屏回来，壁纸变白 / 不重绘

- 保持「壁纸」一行的「自动」开关开启（默认开启）。
- 应用监听解锁、屏幕唤醒、系统唤醒和显示重配事件；确认出现了新的 `Display is turned on` 记录后，等待 6 秒执行 `killall WindowManager`。
- **没有任何轮询定时器**，也不会因为读取历史日志而误触发。
- 关闭自动开关后不再检测，但仍可点「恢复」立即执行一次。

### 2. SoundBridge 声音跑到了显示器

- 平时**完全不做后台检测**，只在应用启动、打开面板、点击「恢复」时读取当前状态。
- 默认输出意外回退到物理 HDMI 或虚拟代理消失时，点 SoundBridge 那一行的恢复按钮，按原有规则处理（结束 Host → 等 App 拉起 → 必要时重启 App，最多观察 25 秒）。
- 如果当前输出是内置扬声器、耳机等其它设备，**不会切走**；如果 SoundBridge App 没有运行，点「恢复」会先打开它再恢复。

### 3. 菜单栏状态一眼可见

- 菜单栏只有一个图标：盾牌 + 右侧上下两个状态点，上 = 壁纸，下 = SoundBridge。
- 颜色含义：绿 = 正常，蓝 = 恢复中，橙 = 需要处理，灰 = 未启用 / 未运行 / 其它输出，红 = 异常。
- 图标按「状态 + 明暗外观」缓存，只在变化时重绘；空闲时几乎不占 CPU，也没有持续的定时器和状态文件写入。

## 从源码构建

要求 macOS 14+，已安装 Xcode Command Line Tools（`swiftc`）。

```sh
./build.sh        # 生成 dist/Mac 守护精灵.app（arm64 + x86_64 通用二进制）
./test.sh         # 编译并运行单元测试
```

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
Tests/main.swift          # 状态机、事件去重、UID 解析等单元测试
Tools/make-icon.swift     # 生成 Resources/AppIcon.icns
docs/                     # 使用说明图与真实运行截图
Resources/Info.plist
```
