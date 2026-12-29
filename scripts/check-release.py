"""Preflight this project's single-module HarmonyOS APP, without using signing keys."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import zipfile
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Sources"))
from companion import BUNDLE, check_package


def read_pack(archive):
    # Bound both layers before decompressing. Never extract an archive-supplied path.
    names = archive.namelist()
    if (len(set(names)) != len(names)
            or sum(item.file_size for item in archive.infolist()) > 128 * 1024 * 1024
            or archive.getinfo("pack.info").file_size > 524288 or archive.testzip()):
        raise SystemExit("包内有重复、过大或损坏的文件。")
    return json.loads(archive.read("pack.info"))


def check_metadata(app, hap):
    with zipfile.ZipFile(app) as archive:
        pack = read_pack(archive)
        package, = pack["packages"]
        module, = pack["summary"]["modules"]
        name, = [n for n in archive.namelist() if n.lower().endswith((".hap", ".hsp"))]
        if (name != package["name"] + ".hap" or package["moduleType"] != "entry"
                or package["deviceType"] != ["phone"] or module["deviceType"] != ["phone"]
                or module["distro"]["moduleType"] != "entry" or module["distro"]["moduleName"] != "entry"
                or module["apiVersion"]["releaseType"] != "Release"):
            raise SystemExit("需要手机 entry 包和正式版 SDK。")
        hap.write_bytes(archive.read(name))

    with zipfile.ZipFile(hap) as archive:
        if read_pack(archive) != pack:
            raise SystemExit("APP 与内嵌 HAP 的 pack.info 不一致。")
        # Keep bundle, entry point, minimum version and permissions aligned with the Mac client.
        check_package(hap)
        manifest = json.loads(archive.read("module.json"))
    meta = manifest["app"]
    summary = pack["summary"]["app"]
    if (summary["bundleName"] != BUNDLE or summary["version"]["code"] != meta["versionCode"]
            or summary["version"]["name"] != meta["versionName"]
            or manifest["module"]["name"] != "entry" or manifest["module"]["deviceTypes"] != ["phone"]):
        raise SystemExit("包名、版本或手机模块信息不一致。")
    if meta["debug"] is not False or meta["buildMode"] != "release" or meta["apiReleaseType"] != "Release":
        raise SystemExit("拒绝调试包或非正式版 API。")
    return meta["versionCode"]


def verify(path, tool):
    # Certificates, profiles and tool diagnostics may contain personal information.
    def run(*args):
        return subprocess.run([*tool, *args], cwd=path.parent, stdin=subprocess.DEVNULL,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)

    profile = path.with_suffix(".p7b")
    result = run("verify-app", "-inFile", path, "-outCertChain", path.with_suffix(".cer"),
                 "-outProfile", profile)
    if result.returncode:
        # Only the SDK's explicit unsigned result is eligible for cloud-signing preflight.
        if (b"Verify Hap failed, signature not found." in result.stdout
                and b"No Hap Signing Block before ZIP Central Directory" in result.stdout):
            return False
        raise SystemExit("APP 或 HAP 签名验证失败。")
    report = path.with_suffix(".json")
    if run("verify-profile", "-inFile", profile, "-outFile", report).returncode:
        raise SystemExit("Profile 验证失败。")
    data = json.loads(report.read_bytes())
    content = data["content"]
    if (data["verifiedPassed"] is not True or content["type"] != "release"
            or content["bundle-info"]["bundle-name"] != BUNDLE):
        raise SystemExit("需要与本项目匹配的发布 Profile，不能使用调试签名。")
    return True


def check(path, allow_unsigned):
    if path.suffix != ".app" or not path.is_file() or path.stat().st_size > 128 * 1024 * 1024:
        raise SystemExit("请指定 assembleApp 生成的鸿蒙 .app 文件（限 128 MiB）。")
    with tempfile.TemporaryDirectory() as directory:
        app, hap = Path(directory) / "bundle.app", Path(directory) / "entry.hap"
        app.write_bytes(path.read_bytes())
        version = check_metadata(app, hap)
        root = os.environ.get("DEVECO_CLI_CLT_PATH")
        jar = Path(root or "") / "sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar"
        if not root or not jar.is_file():
            raise SystemExit("请设置 DEVECO_CLI_CLT_PATH 指向华为 Command Line Tools 目录。")
        java = Path(os.environ["JAVA_HOME"]) / "bin/java" if os.environ.get("JAVA_HOME") else "java"
        tool = [java, "-jar", jar.resolve()]
        signed = verify(app, tool)
        # Hvigor signs the publishing APP. AppGallery signs its HAPs after unpacking.
        # Still reject any corrupt or debug inner signature, even in preflight mode.
        if verify(hap, tool) and not signed:
            raise SystemExit("内嵌 HAP 已签名，但提交用 APP 缺少发布签名。")
    if not signed and not allow_unsigned:
        raise SystemExit("未签名。仅云签名前的结构预检可使用 --allow-unsigned。")
    status = "发布签名本地校验通过，仍需平台校验" if signed else "未签名，仅结构预检通过，仍需云签名"
    print(f"{BUNDLE} · versionCode {version} · {status}。")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="投屏助手 HarmonyOS 发布包预检", allow_abbrev=False)
    parser.add_argument("app", type=Path)
    parser.add_argument("--allow-unsigned", action="store_true", help="仅供上传云签名前预检未签名产物")
    options = parser.parse_args()
    try:
        check(options.app, options.allow_unsigned)
    except (OSError, ValueError, KeyError, TypeError, AttributeError, RuntimeError,
            zipfile.BadZipFile, zlib.error, EOFError, subprocess.SubprocessError):
        sys.exit("检查失败。请检查 APP/HAP 完整性、包名、版本码、权限以及华为工具与 JDK 21。")
