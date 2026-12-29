"""Forward one USB HarmonyOS screen as a serial line and length-prefixed JPEGs."""
import hashlib
import json
import os
from pathlib import Path
import secrets
import select
import signal
import socket
import subprocess
import sys
import time

RESOURCES = Path(__file__).resolve().parent
HDC = str(RESOURCES / "tools" / "hdc")
AGENT = RESOURCES / "agent.so"
AGENT_SHA256 = "5dfbaca7e274a85bece8f225148ceb759b94d7319b956b9a7ea40d37944e4a9b"
REMOTE = "localabstract:uitest_socket"
stopping = False


def stop(*_):
    global stopping
    stopping = True


def hdc(*args):
    try:
        return subprocess.check_output(
            [HDC, *args], stdin=subprocess.DEVNULL, stderr=subprocess.PIPE,
            timeout=6, text=True, errors="replace", start_new_session=True
        ).strip()
    except (OSError, subprocess.SubprocessError) as exc:
        raise RuntimeError("无法执行 HDC 命令，请检查 USB 连接。") from exc


def select_device(output):
    rows = (line.split() for line in output.splitlines())
    devices = [row[0] for row in rows if row[1:3] == ["USB", "Connected"]]
    if not devices:
        raise RuntimeError("未找到已授权的手机。请解锁设备，连接 USB 数据线，开启 USB 调试并允许本机调试。")
    if len(devices) != 1:
        raise RuntimeError("检测到多台 USB 设备。请只保留需要投屏的那一台。")
    return devices[0]


def session_pid(target, command):
    # The random extension name identifies this session even if a PID is reused.
    for line in hdc(*target, "shell", "ps -ef").splitlines():
        row = line.split(maxsplit=7)
        if len(row) == 8 and row[1].isdigit() and row[7] == command:
            return row[1]
    return None


def stream(port, timeout=6):
    request = {
        "module": "com.ohos.devicetest.hypiumApiHelper", "method": "Captures",
        "params": {"api": "startCaptureScreen", "args": {"options": {"scale": 0.5}}},
        "request_id": str(time.time_ns()),
    }
    with socket.create_connection(("127.0.0.1", port), timeout=5) as conn:
        conn.sendall(json.dumps(request, separators=(",", ":")).encode() + b"\n")
        pending = bytearray()
        ready = False
        deadline = time.monotonic() + timeout
        # A static screen sends no updates. Keep checking the parent pipe even then.
        while not stopping:
            inputs, _, _ = select.select([conn, 0], [], [], 0.2)
            if 0 in inputs and not os.read(0, 1024):
                return
            if deadline is not None and time.monotonic() > deadline:
                raise RuntimeError("手机投屏服务未响应，请检查手机是否已解锁。")
            if conn not in inputs:
                continue
            chunk = conn.recv(256 * 1024)
            if not chunk:
                raise RuntimeError("手机投屏连接已断开。")
            pending.extend(chunk)
            if not ready:
                if len(pending) > 4096 and b"\n" not in pending:
                    raise RuntimeError("手机投屏服务响应无效。")
                if b"\n" not in pending:
                    continue
                header, _, pending = pending.partition(b"\n")
                if json.loads(header).get("result") is not True:
                    raise RuntimeError("手机拒绝启动投屏。")
                ready = True
            while (end := pending.find(b"\xff\xd9")) >= 0:
                start = pending.find(b"\xff\xd8\xff")
                if not 0 <= start < end:
                    raise RuntimeError("手机画面格式异常。")
                deadline = None
                frame = pending[start:end + 2]
                del pending[:end + 2]
                packet = memoryview(len(frame).to_bytes(4, "big") + frame)
                while packet and not stopping:
                    readable, writable, _ = select.select([0], [1], [], 0.2)
                    if readable and not os.read(0, 1024):
                        return
                    if writable:
                        packet = packet[os.write(1, packet[:4096]):]
            if len(pending) > 16 * 1024 * 1024:
                raise RuntimeError("手机画面数据不完整。")


def main():
    serial = select_device(hdc("list", "targets", "-v"))
    target = ("-t", serial)
    if not AGENT.is_file() or hashlib.sha256(AGENT.read_bytes()).hexdigest() != AGENT_SHA256:
        raise RuntimeError("投屏组件缺失或校验失败，请重新运行安装脚本。")
    if "arm64" not in hdc(*target, "shell", "param get const.product.cpu.abilist"):
        raise RuntimeError("需要支持 ARM64 的鸿蒙真机。")
    if "uitest start-daemon singleness" in hdc(*target, "shell", "ps -ef"):
        raise RuntimeError("设备投屏服务正被使用。请先退出其他投屏或自动化工具，稍后重试。")

    # Never replace an existing agent.so or stop another tool's daemon.
    name = f"hm_{secrets.token_hex(8)}.so"
    remote = f"/data/local/tmp/{name}"
    command = f"uitest start-daemon singleness --extension-name {name}"
    try:
        hdc(*target, "file", "send", str(AGENT), remote)
        checksum = hdc(*target, "shell", f"sha256sum {remote}")
        if not checksum.startswith(AGENT_SHA256 + " "):
            raise RuntimeError("无法校验手机临时组件。请检查 USB 调试权限并重试。")
        hdc(*target, "shell", command)
        if not session_pid(target, command):
            raise RuntimeError("无法启动投屏服务，请确认设备支持鸿蒙 UITest 扩展。")
        with socket.socket() as probe:
            probe.bind(("127.0.0.1", 0))
            port = probe.getsockname()[1]
        local = f"tcp:{port}"
        if "result:OK" not in hdc(*target, "fport", local, REMOTE):
            raise RuntimeError("无法建立 USB 投屏通道。")
        try:
            print(serial, flush=True)
            stream(port)
        finally:
            hdc(*target, "fport", "rm", local, REMOTE)
    finally:
        pid = session_pid(target, command)
        if pid:
            # Only the exact command with our per-session filename may be stopped.
            hdc(*target, "shell", f'if ps -ef | grep -qE "^[^ ]+ +{pid} +.* {command}$"; then kill -9 {pid}; fi')
        hdc(*target, "shell", f"rm -f {remote}")


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    try:
        main()
    except BrokenPipeError:
        pass
    except RuntimeError as exc:
        sys.exit(str(exc))
    except (OSError, ValueError):
        sys.exit("读取手机画面失败，请检查 USB 连接后重试。")
