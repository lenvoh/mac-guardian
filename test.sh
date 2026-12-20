#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build

SOURCES=(
  Sources/AppLog.swift
  Sources/Settings.swift
  Sources/Model/StatusModel.swift
  Sources/Wallpaper/WallpaperEventTracker.swift
  Sources/Wallpaper/WallpaperGuard.swift
  Sources/SoundBridge/CoreAudio.swift
  Sources/SoundBridge/ProcessList.swift
  Sources/SoundBridge/SoundBridgeTypes.swift
  Sources/SoundBridge/SoundBridgeEnvironment.swift
  Sources/SoundBridge/RecoveryEngine.swift
  Tests/main.swift
)

/usr/bin/swiftc -O -D DEBUG -swift-version 5 \
  -framework AppKit -framework CoreGraphics -framework CoreAudio \
  -o .build/tests "${SOURCES[@]}"
.build/tests
