"""HDC session for H.264 video or optional companion HEVC and system audio."""
import argparse
import hashlib
import os
from pathlib import Path
import re
import secrets
import select
import signal
import socket
import struct
import subprocess
import sys
import time

RESOURCES = Path(__file__).resolve().parent
sys.path.insert(0, str(RESOURCES))  # -I excludes even the signed app resource folder.
from connection import device, select_device
from companion import BUNDLE, ensure_installed

HDC = str(RESOURCES / "tools" / "hdc")
AGENT = RESOURCES / "capture.so"
AGENT_SHA256 = "98bbc964fef1c4d17b446ec717102b855d09224b23fc1872bf70e1f928d010dd"
REMOTE = "localabstract:scrcpy_grpc_socket"
OPTIONS = " -scale 1 -frameRate 30 -bitRate 12582912 -p 5000 -iFrameInterval 2000"
MAX_FRAME = 16 * 1024 * 1024
stopping = False


def stop(*_):
    global stopping
    stopping = True


def hdc(*args):
    try:
        return subprocess.check_output(
            [HDC, *args], stdin=subprocess.DEVNULL, stderr=subprocess.PIPE,
            timeout=60 if args[2:3] == ("install",) else 10, text=True, errors="replace", start_new_session=True
        ).strip()
    except (OSError, subprocess.SubprocessError) as exc:
        raise RuntimeError("无法执行 HDC 命令，请检查连接和调试授权。") from exc


def session_pid(target, command):
    # The random extension name identifies this session even if a PID is reused.
    for line in hdc(*target, "shell", "ps -ef").splitlines():
        row = line.split(maxsplit=7)
        if len(row) == 8 and row[1].isdigit() and row[7] == command:
            return row[1]
    return None


def varint(data, offset):
    value = 0
    for shift in range(0, 64, 7):
        if offset >= len(data):
            break
        byte = data[offset]
        offset += 1
        value |= (byte & 127) << shift
        if byte < 128:
            return value, offset
    raise ValueError("invalid protobuf integer")


def fields(data):
    # The xdevice scrcpy.proto response uses only varints and length-delimited fields.
    pos = 0
    while pos < len(data):
        tag, pos = varint(data, pos)
        if tag & 7 not in (0, 2) or tag < 8:
            raise ValueError("invalid protobuf tag")
        value, pos = varint(data, pos)
        if tag & 7 == 2:
            if value > len(data) - pos:
                raise ValueError("truncated protobuf field")
            value, pos = data[pos:pos+value], pos + value
        yield tag >> 3, value


def video_data(message):
    # ReplyMessage.payload is a map; entries can arrive in any order.
    for number, item in fields(message):
        if number == 3:
            entry = dict(fields(item))
            if entry.get(1) == b"data":
                frame = dict(fields(entry.get(2, b""))).get(5)
                if isinstance(frame, bytes) and frame.startswith((b"\x00\x00\x01", b"\x00\x00\x00\x01")):
                    return frame
    raise ValueError("invalid H.264 response")


def packets(pending):
    while len(pending) >= 5:
        size = int.from_bytes(pending[1:5], "big")
        if pending[0] or not 0 < size <= MAX_FRAME:
            raise ValueError("invalid gRPC header")
        if len(pending) < size + 5:
            return
        message = bytes(pending[5:5+size])
        del pending[:5+size]
        yield video_data(message)


def rpc(port, method):
    # macOS curl handles HTTP/2 framing, flow control and trailers. Never use a proxy.
    return ["/usr/bin/curl", "-q", "-sSN", "--noproxy", "*", "--http2-prior-knowledge",
            "-H", "content-type: application/grpc", "-H", "te: trailers", "--connect-timeout", "4",
            "--data-binary", "@-", f"http://127.0.0.1:{port}/ScrcpyService/{method}"]


def chunks(source, timeout, ready=lambda: True):
    deadline = time.monotonic() + timeout
    while not stopping:
        inputs, _, _ = select.select([source, 0], [], [], 0.25)
        if 0 in inputs and not os.read(0, 1):
            return
        if deadline and time.monotonic() > deadline:
            raise RuntimeError("连接超时，请检查设备授权并解锁手机。")
        if source in inputs:
            chunk = os.read(source.fileno(), 256 * 1024)
            if not chunk:
                raise RuntimeError("设备数据流已断开。")
            yield chunk
            if ready():  # A still display need not send any further frames.
                deadline = None


def output(data):
    buf = memoryview(data)
    while buf and not stopping:
        readers, writers, _ = select.select([0], [1], [], 0.25)
        if 0 in readers and not os.read(0, 1):
            raise BrokenPipeError()
        if writers:
            buf = buf[os.write(1, buf[:65536]):]


def stream(port, timeout=10):
    empty = bytes(5)  # gRPC Empty request
    with subprocess.Popen(rpc(port, "onStart"), stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL) as process:
        try:
            process.stdin.write(empty)
            process.stdin.close()
            pending = bytearray()
            # Require a full frame rather than just a transport acknowledgement.
            first = True
            for block in chunks(process.stdout, timeout, lambda: not first):
                pending.extend(block)
                for frame in packets(pending):
                    first = False
                    output(len(frame).to_bytes(4, "big") + frame)
        finally:
            try:
                subprocess.run(rpc(port, "onEnd"), input=empty, stdout=subprocess.DEVNULL,
                               stderr=subprocess.DEVNULL, timeout=1.5)
            except subprocess.TimeoutExpired:
                pass
            if process.poll() is None:
                process.terminate()


def receive_hevc(client, timeout):
    pending = bytearray()
    initial = True
    ready = False
    # Only a VCL NAL (type 0..31) carries picture data. VPS/SPS/PPS may arrive alone.
    picture = re.compile(rb"\x00\x00\x01[\x00-\x3f]")
    for block in chunks(client, timeout, lambda: ready):
        pending.extend(block)
        while len(pending) >= 4:
            if pending.startswith(b"HMV1"):
                if len(pending) < 12:
                    break
                if not all(1 <= n <= 16384 for n in struct.unpack_from(">II", pending, 4)):
                    raise RuntimeError("H.265 手机屏幕尺寸无效。")
                # Swift expects dimensions first, then tagged resize notifications.
                output(pending[4:12] if initial else pending[:12])
                del pending[:12]
                initial = False
                continue
            if initial:
                raise RuntimeError("H.265 助手协议不匹配。")
            size = int.from_bytes(pending[:4], "big")
            if not 5 <= size <= MAX_FRAME:
                raise RuntimeError("H.265 数据包长度无效。")
            end = 4 + size
            if len(pending) < end:
                break
            if not pending.startswith((b"\x00\x00\x01", b"\x00\x00\x00\x01"), 4, end):
                raise RuntimeError("H.265 数据格式无效。")
            output(pending[:end])
            if not ready and picture.search(pending, 4, end):
                ready = True
            del pending[:end]


def companion(serial, package, hevc):
    # An opt-in, local-only reverse tunnel. The phone starts capture after consent.
    target = ("-t", serial)
    if package is not None:
        if cancelled():
            return
        ensure_installed(hdc, target, package)
        if cancelled():
            return
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        listener.listen(1)
        port, label = (39282, "H.265") if hevc else (39281, "音频")
        phone, mac = f"tcp:{port}", f"tcp:{listener.getsockname()[1]}"
        if "result:OK" not in hdc(*target, "rport", phone, mac):
            raise RuntimeError(f"无法建立{label}通道，请检查手机和 {port} 端口是否可用。")
        try:
            if package is not None:
                mode = " --ps mode hevc" if hevc else ""
                reply = hdc(*target, "shell", f"aa start -a EntryAbility -b {BUNDLE}{mode}")
                if "success" not in reply.lower():
                    raise RuntimeError("无法启动「投屏助手」，请在手机检查安装与授权。")
            output((serial + "\n").encode() if hevc else b"READY\n")
            deadline = time.monotonic() + 120 if hevc else None
            while not stopping:
                ready, _, _ = select.select([0, listener], [], [], 0.3)
                if 0 in ready and not os.read(0, 1):
                    return
                if hevc and time.monotonic() >= deadline:
                    raise RuntimeError("H.265 连接超时，请在手机上确认共享屏幕。")
                if listener not in ready:
                    continue
                with listener.accept()[0] as client:
                    if hevc:
                        return receive_hevc(client, deadline - time.monotonic())
                    header = bytearray()
                    for block in chunks(client, 120, lambda: len(header) == 4):
                        if len(header) < 4:
                            need = 4 - len(header)
                            header.extend(block[:need])
                            block = block[need:]
                            if len(header) < 4:
                                continue
                            if header != b"HMA1":
                                raise RuntimeError("音频助手协议不匹配。")
                        if block:
                            output(block)
                    return
        finally:
            hdc(*target, "fport", "rm", phone, mac)


def audio(serial, package=None):
    companion(serial, package, hevc=False)


def cancelled():
    return stopping or bool(select.select([0], [], [], 0)[0] and not os.read(0, 1))


def mirror(serial):
    target = ("-t", serial)
    if not AGENT.is_file() or hashlib.sha256(AGENT.read_bytes()).hexdigest() != AGENT_SHA256:
        raise RuntimeError("投屏组件缺失或校验失败，请重新运行安装脚本。")
    if "arm64" not in hdc(*target, "shell", "param get const.product.cpu.abilist"):
        raise RuntimeError("需要支持 ARM64 的鸿蒙真机。")
    if "uitest start-daemon singleness" in hdc(*target, "shell", "ps -ef"):
        raise RuntimeError("设备投屏服务正被使用。请先退出其他投屏或自动化工具，稍后重试。")

    if cancelled():
        return
    name = f"hm_{secrets.token_hex(8)}.so"
    remote = f"/data/local/tmp/{name}"
    command = f"uitest start-daemon singleness --extension-name {name}" + OPTIONS
    try:
        hdc(*target, "file", "send", str(AGENT), remote)
        checksum = hdc(*target, "shell", f"sha256sum {remote}")
        if not checksum.startswith(AGENT_SHA256 + " "):
            raise RuntimeError("无法校验手机临时组件。请检查调试权限。")
        if cancelled():
            return
        hdc(*target, "shell", command)
        time.sleep(0.25)
        if not session_pid(target, command):
            raise RuntimeError("手机无法启动 H.264 服务，请确认手机系统支持该 UITest 扩展。")
        with socket.socket() as probe:
            probe.bind(("127.0.0.1", 0))
            port = probe.getsockname()[1]
        local = f"tcp:{port}"
        if "result:OK" not in hdc(*target, "fport", local, REMOTE):
            raise RuntimeError("无法建立投屏通道。")
        try:
            print(serial, flush=True)
            stream(port)
        finally:
            hdc(*target, "fport", "rm", local, REMOTE)
    finally:
        pid = session_pid(target, command)
        if pid:
            hdc(*target, "shell", f'if ps -ef | grep -qE "^[^ ]+ +{pid} +.* {command}$"; then kill -9 {pid}; fi')
        hdc(*target, "shell", f"rm -f {remote}")


def main(address="", hevc_package=None):
    with device(hdc, address) as serial:
        if hevc_package is None:
            mirror(serial)
        else:
            companion(serial, hevc_package, hevc=True)


def cli(args):
    package = RESOURCES / "AudioCompanion.hap"
    if args[:1] == ["--audio"]:
        if len(args) not in (2, 3):
            raise RuntimeError("请指定音频设备及可选的 HAP 路径。")
        audio(args[1], Path(args[2]) if len(args) == 3 else package)
    elif args[:1] == ["--hevc"]:
        parser = argparse.ArgumentParser(prog="bridge.py --hevc", allow_abbrev=False)
        parser.add_argument("address", nargs="?", default="")
        parser.add_argument("--hap", type=Path, default=package)
        options = parser.parse_args(args[1:])
        main(options.address, options.hap)
    else:
        main(args[0] if args else "")


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    try:
        cli(sys.argv[1:])
    except BrokenPipeError:
        pass
    except RuntimeError as exc:
        sys.exit(str(exc))
    except (OSError, ValueError, TypeError):
        sys.exit("读取手机数据失败，请检查设备连接和组件版本。")
