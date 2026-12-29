"""Check the secure companion on explicit HEVC or audio use."""
import json
from pathlib import Path
import zipfile

BUNDLE = "dev.harmonymirror.audio"
MIN_VERSION = 5


def require_secure_version(version):
    if type(version) is not int or version < MIN_VERSION:
        raise RuntimeError("请更新手机上的「PCM投屏助手」或选择新版签名 HAP，旧版不支持安全连接。")


def check_package(path):
    # Check identity and requested permissions before sending the HAP. Signature
    # verification and device authorization are enforced by the phone installer.
    try:
        with zipfile.ZipFile(path) as hap:
            if hap.namelist().count("module.json") != 1 or hap.getinfo("module.json").file_size > 524288:
                raise ValueError()
            meta = json.loads(hap.read("module.json"))
        module = meta["module"]
        permissions = {item["name"] for item in module.get("requestPermissions", [])}
        if (meta["app"]["bundleName"] != BUNDLE or module["mainElement"] != "EntryAbility"
                or "phone" not in module["deviceTypes"] or module["type"] != "entry"
                or permissions != {"ohos.permission.INTERNET", "ohos.permission.KEEP_BACKGROUND_RUNNING"}):
            raise ValueError()
    except (OSError, ValueError, AttributeError, TypeError, KeyError, zipfile.BadZipFile, RuntimeError) as exc:
        raise RuntimeError("请选择本项目为手机签名的「PCM投屏助手」HAP，包名、入口或权限不符。") from exc
    require_secure_version(meta["app"].get("versionCode"))


def ensure_installed(hdc, target, path):
    def installed():
        reply = hdc(*target, "shell", f"bm dump -n {BUNDLE}")
        if not reply.startswith(BUNDLE + ":"):
            return False
        try:
            info = json.loads(reply.partition(":")[2])
        except ValueError as exc:
            raise RuntimeError("无法读取手机上的「PCM投屏助手」版本，请检查调试连接。") from exc
        # Nested components also have versionCode fields, often zero.
        require_secure_version(info.get("versionCode") if isinstance(info, dict) else None)
        return True

    if installed():
        return
    if not path.is_file():
        raise RuntimeError("AUDIO_APP_REQUIRED")
    check_package(path)
    try:
        hdc(*target, "install", str(path.resolve()))
    except RuntimeError as exc:
        raise RuntimeError("投屏助手安装失败，请确认手机已授权并检查签名。") from exc
    if not installed():
        raise RuntimeError("手机未完成安装。请检查签名、调试 Profile、手机授权和系统版本。")


if __name__ == "__main__":
    import sys
    try:
        check_package(Path(sys.argv[1]))
    except RuntimeError as error:
        sys.exit(str(error))
