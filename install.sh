#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
case "${1:-}" in
    "") launch=yes ;;
    --no-open) launch=no ;;
    --help) echo "用法：bash install.sh [--no-open]    安装到 ~/Applications，默认安装后启动。"; exit 0 ;;
    *) echo "未知参数。使用 bash install.sh --help 查看用法。" >&2; exit 2 ;;
esac

fail() { echo "安装失败。$*" >&2; exit 1; }
[[ "$(uname -s)" = Darwin ]] || fail "需要 macOS。"
major="$(sw_vers -productVersion | cut -d. -f1)"
((major >= 13)) || fail "需要 macOS 13 或更高版本。"
arch="$(uname -m)"
if [[ "$(sysctl -n hw.optional.arm64 2>/dev/null || true)" = 1 ]]; then arch=arm64; fi
[[ "$arch" = arm64 || "$arch" = x86_64 ]] || fail "不支持此 Mac 架构。"

echo "1/4  检查 Apple 命令行工具（${arch}）"
has_tools() {
    xcode-select -p >/dev/null 2>&1 &&
        xcrun --find swiftc >/dev/null 2>&1 &&
        /usr/bin/python3 -I -c 'import sys; sys.exit(sys.version_info < (3, 8))' >/dev/null 2>&1
}
if ! has_tools; then
    echo "请在系统窗口中确认安装 Apple Command Line Tools。完成后会继续，无需安装完整 Xcode。"
    xcode-select --install || fail "请先在系统软件更新中完成命令行工具安装。"
    for ((i=0; i<360; i++)); do
        has_tools && break
        sleep 5
    done
    has_tools || fail "等待超时。完成命令行工具安装后请重试。"
fi

dest="${HM_APP_DIR:-$HOME/Applications}"
target="$dest/鸿蒙投屏.app"
id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' Resources/Info.plist)"
mkdir -p "$dest"
if [[ -e "$target" || -L "$target" ]]; then
    [[ ! -L "$target" && "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$target/Contents/Info.plist" 2>/dev/null || true)" = "$id" ]] ||
        fail "已有其他同名文件，未覆盖。请检查 $target"
    if /usr/bin/pgrep -x HarmonyMirror >/dev/null; then fail "请先退出鸿蒙投屏再更新。"; fi
fi

stage="$(mktemp -d "$dest/.hm-install.XXXXXXXX")"
cleanup() {
    if [[ -d "$stage/previous.app" && ! -e "$target" ]]; then
        mv "$stage/previous.app" "$target" || { echo "请从 $stage/previous.app 恢复旧版。" >&2; return; }
    fi
    rm -rf "$stage"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
app="$stage/鸿蒙投屏.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
echo "2/4  准备并校验运行依赖"
/usr/bin/python3 -IB scripts/dependencies.py "$contents/Resources/tools" "$arch" "$target/Contents/Resources"
"$contents/Resources/tools/hdc" -v
echo "3/4  在这台 Mac 上编译应用"
cp Resources/Info.plist "$contents/"
cp Resources/Preview.icns Sources/bridge.py "$contents/Resources/"
xcrun swiftc -O -swift-version 5 -target "$arch-apple-macosx13.0" Sources/PhoneView.swift Sources/main.swift -o "$contents/MacOS/HarmonyMirror"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
echo "4/4  安装到 $target"
if [[ -d "$target" ]]; then mv "$target" "$stage/previous.app"; fi
mv "$app" "$target"
echo "安装完成。请用数据线连接一台已授权 USB 调试的鸿蒙手机。"
if [[ "$launch" = yes ]]; then open "$target"; fi
