"""Prepare only the pinned HDC and H.264 screen capture files used at runtime."""
import hashlib
import io
import shutil
import subprocess
import sys
import zipfile
import zlib
from pathlib import Path

SDK = "https://repo.huaweicloud.com/openharmony/os/7.0-Release/"
# Each range begins at a DEFLATE block boundary and includes the final toolchains
# ZIP directory. The offsets and hashes are specific to the dated SDK release.
PACKAGES = {
    "arm64": (
        "L2-SDK-MAC-M1-PUBLIC_20260829.tar.gz", "1308312454-1350296371",
        "391943a219a42f13c2f8725e6bdae93ef06ceee982381d32cbb013ae9c79c041",
        "8dcc254599840b874ee72e415fed27c0c91f52018fa4cab3a51d913a020e60b4",
        "fab4cba98fdd07361addf6abc4c1315f6a3379ec88d8aec1aa19a45376264d74",
    ),
    "x86_64": (
        "ohos-sdk-mac-public_20260829.tar.gz", "1388627006-1430618452",
        "f0a50eb6b94b0c6826541adcf8d5807d3f10591420b14f743930d20fbaceda60",
        "49ec3e7ff1ff94ce34dc30c487b8ba650dbf5f7388d9496d71e9b59752187b8f",
        "9b231ecbc6436257010284cb1e7fca2617abedbee5d0ec38d428534427359048",
    ),
}
FILES = ("hdc", "libusb_shared.dylib", "NOTICE.txt", "oh-uni-package.json")
WHEEL = ("https://mirrors.huaweicloud.com/repository/pypi/xdevice-devicetest/"
         "26.0.0.500/xdevice_devicetest-26.0.0.500-py3-none-any.whl")
WHEEL_SHA = "810b2d33bb86a6fe91c5f24fe9bc33cc3937e3af84ce1d760e3257bb648f9c06"
AGENT_SHA = "98bbc964fef1c4d17b446ec717102b855d09224b23fc1872bf70e1f928d010dd"


def digest(data):
    return hashlib.sha256(data).hexdigest()


def download(url, expected, byte_range=None):
    command = ["/usr/bin/curl", "-q", "-fLsS", "--proto", "=https", "--proto-redir", "=https",
               "--connect-timeout", "15", "--max-time", "300", "--retry", "2",
               "--max-filesize", "50000000"]
    if sys.stderr.isatty():
        command.extend(["--no-silent", "--progress-bar"])
    if byte_range:
        command.extend(["--range", byte_range])
    data = subprocess.check_output([*command, url])
    if digest(data) != expected:
        raise SystemExit("下载校验失败，已停止安装。请检查网络及代理是否支持 HTTPS 分段下载。")
    return data


def matches(folder, hashes):
    return (all((folder / name).is_file() for name in FILES)
            and all(digest((folder / name).read_bytes()) == sha
                    for name, sha in zip(FILES[:2], hashes)))


def prepare(tools, arch, previous):
    package, span, checksum, hdc_sha, usb_sha = PACKAGES[arch]
    hashes = (hdc_sha, usb_sha)
    tools.mkdir()
    installed = shutil.which("hdc")
    candidates = [previous / "tools",
                  Path("/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains")]
    if installed:
        candidates.append(Path(installed).resolve().parent)
    for candidate in candidates:
        if matches(candidate, hashes):
            print("复用已校验的 HDC 3.2.0f", flush=True)
            for name in FILES:
                shutil.copyfile(candidate / name, tools / name)
            break
    else:
        print("正在从华为云获取 OpenHarmony 7.0 工具链片段（约 42 MB）…", flush=True)
        data = download(SDK + package, checksum, span)
        with zipfile.ZipFile(io.BytesIO(zlib.decompress(data, -15))) as archive:
            for name in FILES:
                (tools / name).write_bytes(archive.read("toolchains/" + name))
    if not matches(tools, hashes):
        raise SystemExit("HDC 或 USB 库校验失败。")
    (tools / "hdc").chmod(0o755)
    for name in FILES[:2]:
        subprocess.run(["/usr/bin/codesign", "--verify", "--strict", str(tools / name)], check=True)

    agent = tools.parent / "capture.so"
    license_name = "xdevice-LICENSE.txt"
    if ((previous / agent.name).is_file() and (previous / license_name).is_file()
            and digest((previous / agent.name).read_bytes()) == AGENT_SHA):
        for name in (agent.name, license_name):
            shutil.copyfile(previous / name, tools.parent / name)
    else:
        print("正在获取鸿蒙真机投屏组件（约 3.3 MB）…", flush=True)
        with zipfile.ZipFile(io.BytesIO(download(WHEEL, WHEEL_SHA))) as wheel:
            agent.write_bytes(wheel.read("devicetest/res/recorder/libscrcpy_server_unix_6.6-20260418.z.so"))
            license_path = "xdevice_devicetest-26.0.0.500.dist-info/licenses/LICENSE"
            (tools.parent / license_name).write_bytes(wheel.read(license_path))
    if digest(agent.read_bytes()) != AGENT_SHA:
        raise SystemExit("投屏组件校验失败。")


if __name__ == "__main__":
    try:
        prepare(Path(sys.argv[1]), sys.argv[2], Path(sys.argv[3]))
    except (OSError, subprocess.CalledProcessError, zlib.error, zipfile.BadZipFile, KeyError) as error:
        sys.exit(f"安装依赖失败，请检查下载网络、磁盘空间和文件权限。\n{error}")
