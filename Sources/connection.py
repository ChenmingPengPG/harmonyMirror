"""Select an authorized USB phone or manage one explicit HDC Wi-Fi connection."""
from contextlib import contextmanager
from ipaddress import IPv4Address
import re


def select_device(output):
    rows = (line.split() for line in output.splitlines())
    devices = [row[0] for row in rows if row[1:3] == ["USB", "Connected"]]
    if not devices:
        raise RuntimeError("未找到已授权的手机。请解锁设备，连接 USB 数据线，开启 USB 调试并允许本机调试。")
    if len(devices) != 1:
        raise RuntimeError("检测到多台 USB 设备。请只保留需要投屏的那一台。")
    return devices[0]


def _validate_address(address):
    host, _, port = address.partition(":")
    try:
        ip = IPv4Address(host)
    except ValueError:
        raise RuntimeError("请填写手机无线调试页面显示的 IPv4 地址和端口，例如 192.168.1.10:5555。") from None
    # Python 3.8 accepts ambiguous leading zeros in IPv4 addresses.
    if str(ip) != host or not re.fullmatch(r"[1-9][0-9]{0,4}", port) or int(port) > 65535:
        raise RuntimeError("请使用 IPv4:端口 格式，端口范围为 1–65535。")


def _connected(hdc, address):
    rows = (line.split() for line in hdc("list", "targets", "-v").splitlines())
    matches = [row for row in rows if row and row[0] == address]
    if not matches:
        return False
    if len(matches) != 1 or matches[0][1:2] != ["TCP"]:
        raise RuntimeError("无法唯一识别指定的 Wi-Fi 设备，请核对地址和端口。")
    if matches[0][2:3] == ["Unauthorized"]:
        raise RuntimeError("请在手机上允许这台 Mac 进行无线调试，然后重新连接。")
    return matches[0][2:3] == ["Connected"]


@contextmanager
def device(hdc, address):
    if not address:
        yield select_device(hdc("list", "targets", "-v"))
        return

    address = address.strip()
    _validate_address(address)
    if _connected(hdc, address):
        yield address
        return

    # Another HDC client may have connected since the first list operation.
    response = hdc("tconn", address).strip()
    created = response in ("Connect OK", "Connect OK.")
    if not created and not response.startswith("[Info]Target is connected, repeat "):
        raise RuntimeError("无法连接手机。请确认 Mac 和手机在同一网络，并核对无线调试地址与端口。")
    try:
        if not _connected(hdc, address):
            raise RuntimeError("指定的 Wi-Fi 设备尚未连接，请检查手机上的无线调试状态。")
        yield address
    finally:
        if created:
            hdc("tconn", address, "-remove")
