#!/bin/bash
# Called only by install.sh --with-helper. Its private staging directory is removed on exit.
set -euo pipefail
umask 077
build="$(cd "$1" && pwd)"
hdc="$2"
fail() { echo "投屏助手签名失败。$*" >&2; exit 1; }
[[ -n "${DEVECO_CLI_CLT_PATH:-}" && -f "$DEVECO_CLI_CLT_PATH/version.txt" ]] ||
    fail "请设置 DEVECO_CLI_CLT_PATH 指向华为 Command Line Tools 26 或更高版本，详见 AudioCompanion/README.md。"
command -v npm >/dev/null && node -e 'process.exit(Number(process.versions.node.split(".")[0]) < 22 ? 1 : 0)' ||
    fail "需要 Node.js 22 或更高版本及 npm。"
JAVA_HOME="$(/usr/libexec/java_home -F -v 21)" || fail "需要 JDK 21。"
export JAVA_HOME
export PATH="$build/node_modules/.bin:$JAVA_HOME/bin:$PATH"

# DevEco registers every connected phone. Reject extra targets and changes during login.
phone() {
    "$hdc" list targets -v | awk 'NF {n++; if ($2=="USB" && $3=="Connected") id=$1}
        END {if (n!=1 || !id) exit 1; print id}'
}
target="$(phone)" || fail "请仅保留一台已授权的 USB 真机，断开其他 HDC 连接。"
echo "将通过华为开发者账号登记当前 USB 真机，申请投屏助手调试证书和 Profile。"
app="$build/AudioCompanion"
mkdir "$app"
mkdir "$app/entry"
cp -R AudioCompanion/{AppScope,hvigor,build-profile.json5,hvigorfile.ts,oh-package.json5} "$app/"
cp -R AudioCompanion/entry/{src,build-profile.json5,hvigorfile.ts,oh-package.json5} "$app/entry/"
if grep -q signingConfigs "$app/build-profile.json5"; then
    fail "工程已配置签名，请直接使用 HM_AUDIO_HAP 指定构建好的包。"
fi
npm install --prefix "$build" --ignore-scripts --no-fund --no-audit @deveco/deveco-cli@1.3.12
cli="$build/node_modules/.bin/devecocli"
"$cli" auth login
teams="$("$cli" auth team list | awk '$1 ~ /^[0-9]+$/ {print $1}')"
[[ -n "$teams" ]] || fail "没有可用的开发者团队，请检查华为开发者实名认证和团队权限。"
team="${HM_TEAM_ID:-$teams}"
[[ "$team" =~ ^[0-9]+$ ]] && grep -Fxq "$team" <<< "$teams" ||
    fail "请设置 HM_TEAM_ID 为要使用的开发者团队 ID。"
current="$(phone)" && [[ "$current" = "$target" ]] || fail "设备连接已变化，请重新运行安装。"
cd "$app"
"$cli" signature generate --product default --type debug --team-id "$team"
"$cli" build --product default --modules entry
[[ -s entry/build/default/outputs/default/entry-default-signed.hap ]] || fail "未生成签名 HAP。"
