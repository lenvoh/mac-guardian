# Mac 守护精灵（MacGuardian）

![Mac 守护精灵使用说明](docs/overview.png?v=2)

如果你的 Mac Mini 常年开着、用 HDMI 连着电视或显示器，可能会遇到这两种烦人的小毛病：

- **电视 / 显示器关掉再打开后，壁纸变黑**，桌面黑乎乎一片，往往只能重启 Mac 才能好；
- **用 HDMI 输出声音时，Mac 上没法直接调音量**，于是装了 SoundBridge；但它偶尔会失效，声音又变回电视，或者干脆没声音。

这个小工具常驻菜单栏，专门处理这两件事：**壁纸黑了自动帮你刷新，SoundBridge 失效时点一下就能切回来**。应用为 `LSUIElement`（不显示 Dock 图标），纯 Swift 原生实现，不依赖 Python 或外部脚本。

## 下载使用

1. 打开 [Releases](https://github.com/lenvoh/mac-guardian/releases/latest)，下载 `MacGuardian-*-macOS.zip`。
2. 解压后把 **Mac 守护精灵.app** 拖进「应用程序」文件夹。
3. 双击打开。由于应用未做 Apple 公证，首次打开如提示“无法验证开发者”，请在 Finder 中**右键 → 打开**（或执行 `xattr -dr com.apple.quarantine "/Applications/Mac 守护精灵.app"`）。
4. 在菜单栏找到盾牌图标，点开后打开「登录自启」开关即可。

系统要求：macOS 14 及以上，支持 Apple Silicon 与 Intel（通用二进制）。

> **SoundBridge 相关功能**需要本机同时使用 SoundBridge（音频虚拟输出应用）；只关心壁纸恢复的话可以单独使用，SoundBridge 那一行不影响其它功能。

## 使用场景

### 1. 电视 / 显示器关掉再打开，壁纸变黑（全自动）

Mac Mini 一直开着，只把电视或显示器关掉；下次再打开时，壁纸经常变黑，只剩一片黑背景，通常重启 Mac 才能恢复。

- 安装后什么都不用做，确认「壁纸」那一行的「自动」开关是开着的（默认开启）。
- 屏幕重新点亮时，应用确认系统产生了新的点亮事件，**等 6 秒后自动让系统重新加载壁纸**，不用重启电脑。
- 它只在屏幕唤醒、解锁、显示变化等时机检查，**没有定时轮询**，也不会因为翻到旧日志而误触发。
- 如果关掉自动开关，它就不再自动检测；需要时可以点「恢复」立即执行一次。

### 2. SoundBridge 偶尔失效，声音变回 HDMI（点一下恢复）

用 HDMI 接电视或显示器输出声音时，Mac 上通常没法直接调音量，所以会装 SoundBridge 来接管声音。但它偶尔会失效，表现是声音又跑回 HDMI / 电视、或者直接没声音，原因不明。

- 声音不对时，点击菜单栏图标，在 **SoundBridge 那一行点「恢复」**，应用会把默认输出切回 SoundBridge 虚拟设备；如果 SoundBridge 当时没运行，会先把它打开再恢复。
- 它**不会在后台一直检测声音**，只在打开面板或点恢复时看一眼，所以平时几乎不耗资源。
- 当前默认输出如果是内置扬声器、耳机等其它设备，**不会自作主张切走**。
- 如果系统里已经找不到用于回退的物理 HDMI 设备，也不会动手，只提示状态。

### 3. 菜单栏图标一眼看清状态

- 菜单栏只有一个盾牌图标：右侧上下两个小圆点，**上 = 壁纸，下 = SoundBridge**。
- 颜色含义：绿 = 正常，蓝 = 正在恢复，橙 = 需要处理，灰 = 未启用 / 未运行 / 当前是其它输出，红 = 异常。
- 只有状态变化时才重画图标，空闲时几乎不占 CPU，也没有定时轮询。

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
