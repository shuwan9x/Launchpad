#!/bin/zsh
# 一键编译并打包 启动台.app
set -euo pipefail
cd "$(dirname "$0")"
work="$(mktemp -d /private/tmp/launchpad-universal.XXXXXX)"
trap 'rm -rf "$work"' EXIT
build_universal() {
  local output="$1" cpu
  shift
  for cpu in arm64 x86_64; do
    echo "Building ${output:t} ($cpu)"
    swiftc -target "$cpu-apple-macosx26.0" -O "$@" -o "$work/$cpu"
  done
  xcrun lipo -create "$work/arm64" "$work/x86_64" -output "$output"
}

# -O：开启优化（默认 -Onone 会让 SwiftUI 泛型、拼音匹配等 CPU 路径慢约 1.6 倍，
# 且二进制大 44%）。一次传入全部源文件默认已是 whole-module optimization。
build_universal Launchpad -disable-sandbox -parse-as-library Sources/*.swift

mkdir -p Launchpad.app/Contents/MacOS Launchpad.app/Contents/Resources
cp Launchpad Launchpad.app/Contents/MacOS/Launchpad
ditto Resources Launchpad.app/Contents/Resources

# 用项目里的 AppIcon.png 生成 macOS 应用图标
if [ -f AppIcon.png ]; then
  ICONSET="$work/AppIcon.iconset"
  mkdir -p "$ICONSET"
  for s in 16 32 128 256 512; do
    sips -z $s $s AppIcon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s * 2)) $((s * 2)) AppIcon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o Launchpad.app/Contents/Resources/AppIcon.icns
fi

cat > Launchpad.app/Contents/Info.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
    <key>CFBundleLocalizations</key><array><string>zh-Hans</string><string>en</string></array>
    <key>CFBundleName</key><string>启动台</string>
    <key>CFBundleDisplayName</key><string>启动台</string>
    <key>CFBundleIdentifier</key><string>com.local.launchpad</string>
    <key>CFBundleExecutable</key><string>Launchpad</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon.icns</string>
    <key>CFBundleShortVersionString</key><string>1.2</string>
    <key>CFBundleVersion</key><string>3</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSAppleEventsUsageDescription</key><string>仅在你选择通过访达卸载时，请求访达将选中的应用移到废纸篓。</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

dock_app="Launchpad.app/Contents/Helpers/Launchpad Dock.app"
mkdir -p "$dock_app/Contents/MacOS" "$dock_app/Contents/Resources"
build_universal "$dock_app/Contents/MacOS/LaunchpadDock" -parse-as-library DockLauncher/main.swift
cp Launchpad.app/Contents/Resources/AppIcon.icns "$dock_app/Contents/Resources/AppIcon.icns"
cat > "$dock_app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Launchpad</string>
    <key>CFBundleDisplayName</key><string>启动台</string>
    <key>CFBundleIdentifier</key><string>com.local.launchpad.dock</string>
    <key>CFBundleExecutable</key><string>LaunchpadDock</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon.icns</string>
    <key>CFBundleVersion</key><string>3</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>LSBackgroundOnly</key><true/>
</dict>
</plist>
PLIST
identity="${SIGN_IDENTITY:--}"
label=com.local.launchpad.trash
helper=Launchpad.app/Contents/MacOS/LaunchpadTrash
mkdir -p Launchpad.app/Contents/Library/LaunchDaemons
cp "Helper/$label.plist" Launchpad.app/Contents/Library/LaunchDaemons/
build_universal "$helper" -import-objc-header Helper/Bridge.h Sources/TrashProtocol.swift Helper/main.swift
codesign --force --sign "$identity" --options runtime --identifier "$label" "$helper"
codesign --force --sign "$identity" --options runtime "$dock_app"
codesign --force --sign "$identity" --options runtime --entitlements Helper/Launcher.entitlements Launchpad.app
for binary in Launchpad.app/Contents/MacOS/Launchpad "$dock_app/Contents/MacOS/LaunchpadDock" "$helper"; do
  slices=" $(xcrun lipo -archs "$binary") "
  for cpu in arm64 x86_64; do
    [[ "$slices" == *" $cpu "* ]] || { echo "$binary missing $cpu" >&2; exit 1; }
  done
  codesign --verify --strict --all-architectures "$binary"
done
codesign --verify --deep --strict --all-architectures Launchpad.app
echo "构建完成: $(pwd)/Launchpad.app"
