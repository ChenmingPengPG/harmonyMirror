#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
/bin/bash -n install.sh
/bin/bash -n scripts/sign-audio.sh
/bin/bash -n 一键安装.command
plutil -lint Resources/Info.plist
/usr/bin/python3 -B -m unittest discover -s Tests -v
swift_test() {
    local name="$1"
    shift
    xcrun swiftc -swift-version 5 "$@" "Tests/$name.swift" -o "$tmp/$name"
    "$tmp/$name"
}
swift_test Coordinates Sources/PhoneView.swift
swift_test DecoderTests Sources/H264Decoder.swift
swift_test AudioTests Sources/H264Decoder.swift Sources/Media.swift
swift_test DirectInputTests Sources/DirectInput.swift
swift_test RecorderTests Sources/Recorder.swift
xcrun swiftc -swift-version 5 -typecheck Sources/*.swift
if [[ -n "${DEVECO_CLI_CLT_PATH:-}" ]]; then
    node Tests/AudioSession.cjs
    node Tests/VideoSession.cjs
    node Tests/Privacy.cjs
else
    echo "未设置 DEVECO_CLI_CLT_PATH，跳过手机端 ArkTS 音视频会话测试。"
fi
