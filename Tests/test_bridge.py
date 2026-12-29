import select
import socket
import ssl
import struct
import sys
import unittest
from base64 import b64decode
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from threading import Event
from unittest.mock import MagicMock, call, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Sources"))
import bridge


class DeviceTests(unittest.TestCase):
    def test_audio_and_h264_keep_their_positional_arguments(self):
        with patch.object(bridge, "main") as video, patch.object(bridge, "audio") as audio:
            bridge.cli([])
            bridge.cli(["192.168.1.9:5555"])
            bridge.cli(["--audio", "one"])
            bridge.cli(["--audio", "two", "test.hap"])
        self.assertEqual(video.call_args_list, [call(""), call("192.168.1.9:5555")])
        self.assertEqual(audio.call_args_list, [call("one", bridge.RESOURCES / "AudioCompanion.hap"),
                                               call("two", Path("test.hap"))])

    def test_only_authorized_usb_device_is_selected(self):
        other = "wifi TCP Connected localhost hdc\nlocked USB Unauthorized localhost hdc\n"
        phone = "mobile\tUSB\tConnected\tlocalhost\thdc\r\n"
        self.assertEqual(bridge.select_device(other + phone), "mobile")
        for listing in ("[Empty]", other, phone + "second USB Connected localhost hdc"):
            with self.subTest(listing=listing), self.assertRaises(RuntimeError):
                bridge.select_device(listing)


# Synthetic x264 video as in DecoderTests. The first access unit includes SPS and PPS.
IDR = b64decode(
    "AAAAAQkQAAAAAWdkAAussgUb8mAiAAADAAIAAAMAeR4oVJAAAAABaOvDyyLAAAAB"
    "ZYiEBL/+6Mn8yysv49Q3s0Yps0mnHMI9HTDq9Ryj5DauJTJ32SFGV5K3VVskIeEA"
    "AAFlD4iEBL/+6Mn8yysv49Q3s0Yps0mnHMI9HTDq9Ryj5DauJTJ32SFGV5K3VVskIeE=")
P_FRAME = b64decode("AAABQZo7EFP//taMsPeAAAABQQ+aOxBT//7WjLD3gA==")
# Uncompressed gRPC ReplyMessage with payload["width"].val_int before
# payload["data"].val_bytes. The IDR needs multi-byte protobuf length fields.
METADATA = bytes.fromhex("10 01 1a 0c 0a 05") + b"width" + bytes.fromhex("12 03 08 a0 01")
FIRST = (bytes.fromhex("00 00 00 00 b1") + METADATA + bytes.fromhex("1a 9e 01 0a 04")
         + b"data" + bytes.fromhex("12 95 01 2a 92 01") + IDR)
SECOND = (bytes.fromhex("00 00 00 00 3b") + METADATA + bytes.fromhex("1a 29 0a 04")
          + b"data" + bytes.fromhex("12 21 2a 1f") + P_FRAME)

# HEVC framing fixtures. Parameter sets and pictures can have different start codes.
DISPLAY = b"HMV1" + struct.pack(">II", 3184, 2232)
VPS = bytes.fromhex("00 00 00 07 00 00 00 01 40 01 80")
PICTURE = bytes.fromhex("00 00 00 06 00 00 01 26 01 80")
NONCE = "0123456789abcdef" * 2


class PacketTests(unittest.TestCase):
    def test_every_split_keeps_the_incomplete_message_for_the_next_read(self):
        for split in range(len(FIRST)):
            with self.subTest(split=split):
                pending = bytearray(FIRST[:split])
                self.assertEqual(list(bridge.packets(pending)), [])
                pending.extend(FIRST[split:] + SECOND + FIRST[:3])
                self.assertEqual(list(bridge.packets(pending)), [IDR, P_FRAME])
                self.assertEqual(pending, FIRST[:3])

    def test_impossible_lengths_and_compression_are_rejected_before_buffering_payload(self):
        for header in (bytes(5), b"\x00\x01\x00\x00\x01", b"\x00\xff\xff\xff\xff", b"\x01\x00\x00\x00\x10"):
            with self.subTest(header=header), self.assertRaises(ValueError):
                list(bridge.packets(bytearray(header)))

    def test_malformed_protobuf_and_non_video_payload_are_not_forwarded(self):
        for message in (b"\x1a\x80", b"\x1a\x05abc", b"\x0f\x00", METADATA,
                        SECOND[5:].replace(b"\x00\x00\x01", b"xyz")):
            with self.subTest(message=message), self.assertRaises(ValueError):
                bridge.video_data(message)


class CompanionTLSTests(unittest.TestCase):
    def test_private_key_only_exists_while_loading_the_certificate(self):
        generate = bridge.subprocess.run
        paths = []

        def openssl(args, **options):
            key = args[args.index("-keyout") + 1]
            paths.append(key)
            self.assertEqual(key.parent.stat().st_mode & 0o777, 0o700)
            result = generate(args, **options)
            self.assertEqual(key.stat().st_mode & 0o777, 0o600)
            return result

        with patch.object(bridge.subprocess, "run", side_effect=openssl):
            context, first = bridge.tls_server()
            self.assertGreaterEqual(context.minimum_version, ssl.TLSVersion.TLSv1_2)
            self.assertNotEqual(first, bridge.tls_server()[1])
        self.assertEqual(len(paths), 2)
        self.assertFalse(any(path.parent.exists() for path in paths))

    def run_session(self, scenario, error):
        # Only HDC and the Swift pipes are simulated. Use real loopback TCP and TLS.
        output = bytearray()
        delivered = Event()
        payload = b"\0\x01\x02\x03"

        def phone(peer, cert, nonce):
            with peer:
                if scenario == "plaintext":
                    peer.sendall(nonce + b"HMA1" + payload)
                    return
                context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
                context.minimum_version = ssl.TLSVersion.TLSv1_2
                context.load_verify_locations(cadata=b64decode(cert, validate=True))
                if scenario == "wrong-cert":
                    with self.assertRaises(ssl.SSLCertVerificationError):
                        context.wrap_socket(peer, server_hostname="127.0.0.1")
                    return
                with context.wrap_socket(peer, server_hostname="127.0.0.1") as secure:
                    self.assertEqual(secure.getpeercert(binary_form=True), b64decode(cert))
                    self.assertIn(secure.version(), ("TLSv1.2", "TLSv1.3"))
                    if scenario == "wrong-nonce":
                        nonce = b"Z" * 32
                    # One TLS record: the payload stays in the TLS buffer after header reads.
                    secure.sendall(nonce + b"HMA1" + payload)
                    if scenario == "valid":
                        self.assertTrue(delivered.wait(2), "payload stalled waiting for a second TCP read")

        def hdc(*args):
            if args[2] == "rport":
                self.tunnel = args[3:]
                self.port = int(args[3].split(":")[1])
                self.assertTrue(49152 <= self.port <= 65535)
                return "result:OK"
            if args[2] == "shell":
                words = args[-1].split()
                self.assertEqual(int(words[words.index("port") + 1]), self.port)
                nonce = words[words.index("nonce") + 1]
                self.assertRegex(nonce, r"^[a-f0-9]{32}$")
                cert = words[words.index("cert") + 1]
                if scenario == "wrong-cert":
                    cert = bridge.tls_server()[1]
                peer = socket.create_connection(("127.0.0.1", int(self.tunnel[1].split(":")[1])), 2)
                self.sender = pool.submit(phone, peer, cert, nonce.encode("ascii"))
                return "success"
            self.assertEqual(args[2:], ("fport", "rm") + self.tunnel)
            return "OK"

        def write(data):
            output.extend(data)
            if output.endswith(payload):
                delivered.set()

        with ThreadPoolExecutor(max_workers=1) as pool, patch.object(bridge, "hdc", side_effect=hdc) as commands, \
                patch.object(bridge, "ensure_installed"), patch.object(bridge, "output", side_effect=write), \
                patch.object(bridge, "select") as poll:
            poll.select.side_effect = lambda r, w, x, t: select.select([fd for fd in r if fd != 0], w, x, t)
            with self.assertRaisesRegex(RuntimeError, error):
                bridge.audio("phone")
            self.sender.result(timeout=3)
            self.assertEqual(commands.call_count, 3)
        self.assertEqual(output, b"READY\n" + (payload if scenario == "valid" else b""))

    def test_pinned_tls_and_matching_nonce_deliver_buffered_pcm(self):
        self.run_session("valid", "断开")

    def test_untrusted_sessions_never_deliver_pcm(self):
        for scenario, error in (("wrong-cert", "安全连接"), ("wrong-nonce", "身份验证"), ("plaintext", "安全连接")):
            with self.subTest(scenario=scenario):
                self.run_session(scenario, error)


class StreamTests(unittest.TestCase):
    def setUp(self):
        # No real curl, HDC, network, clock or file descriptors.
        for name in ("subprocess", "socket", "hdc", "os", "select", "time", "ensure_installed", "tls_server"):
            mock = patch.object(bridge, name)
            mock.start()
            self.addCleanup(mock.stop)
        self.process = bridge.subprocess.Popen.return_value.__enter__.return_value
        self.process.poll.return_value = None
        self.listener = bridge.socket.socket.return_value.__enter__.return_value
        self.listener.getsockname.return_value = ("127.0.0.1", 50001)
        context = MagicMock()
        bridge.tls_server.return_value = (context, "+/8=")
        self.client = context.wrap_socket.return_value.__enter__.return_value
        for name, value in (("token_hex", NONCE), ("randbelow", 848)):
            mock = patch.object(bridge.secrets, name, return_value=value)
            mock.start()
            self.addCleanup(mock.stop)
        bridge.hdc.side_effect = ["Forwardport result:OK", "Start ability successfully.", "OK"]
        self.output = bytearray()

    def feed(self, *blocks, accept=True):
        # Exhaust the source, spend longer than either startup deadline idle, then close stdin.
        pending = list(blocks)
        bridge.time.monotonic.return_value = 0

        def events(readers, writers, errors, timeout):
            self.assertLess(bridge.select.select.call_count, 100, "stream failed to stop")
            if writers:
                return [], writers, []
            if timeout == 0:
                return [], [], []
            if accept and self.listener in readers:
                return [self.listener], [], []
            if pending:
                return [fd for fd in readers if fd != 0], [], []
            if bridge.time.monotonic.return_value == 0:
                bridge.time.monotonic.return_value = 130
                return [], [], []
            return [0], [], []

        def write(fd, data):
            self.assertEqual(fd, 1)
            self.output.extend(data[:5])
            return min(len(data), 5)

        def receive(size):
            if pending:
                data = pending.pop(0)
                if len(data) > size:
                    pending.insert(0, data[size:])
                return data[:size]
            if bridge.time.monotonic.return_value == 0:
                raise ssl.SSLWantReadError()
            return b""

        self.client.recv.side_effect = receive
        bridge.select.select.side_effect = events
        bridge.os.read.side_effect = lambda fd, size: b"" if fd == 0 else pending.pop(0)
        bridge.os.write.side_effect = write

    def test_short_writes_and_a_static_display_do_not_lose_or_end_video(self):
        self.feed(FIRST[:3], FIRST[3:28], FIRST[28:] + SECOND)
        bridge.stream(12345, timeout=0.2)
        expected = b"".join(len(frame).to_bytes(4, "big") + frame for frame in (IDR, P_FRAME))
        self.assertEqual(self.output, expected)
        self.process.stdin.write.assert_called_once_with(bytes(5))
        self.assertEqual(bridge.subprocess.Popen.call_args.args[0][-1],
                         "http://127.0.0.1:12345/ScrcpyService/onStart")
        bridge.os.read.assert_called_with(0, 1)

    def test_incomplete_first_message_still_times_out_and_stops_capture(self):
        self.feed(FIRST[:-1])
        with self.assertRaisesRegex(RuntimeError, "超时"):
            bridge.stream(12345, timeout=0.2)
        self.assertEqual(self.output, b"")
        self.assertEqual(bridge.subprocess.run.call_args.args[0][-1],
                         "http://127.0.0.1:12345/ScrcpyService/onEnd")
        self.process.terminate.assert_called_once()

    def test_audio_handshake_can_span_reads_and_share_a_read_with_pcm(self):
        self.feed(NONCE[:2].encode(), NONCE[2:].encode() + b"H", b"MA", b"1\0\x01", b"\x02\x03")
        with self.assertRaisesRegex(RuntimeError, "断开"):
            bridge.audio("phone")
        self.listener.bind.assert_called_once_with(("127.0.0.1", 0))
        self.assertEqual(self.output, b"READY\n\0\x01\x02\x03")
        self.assertEqual(bridge.hdc.call_args_list, [
            call("-t", "phone", "rport", "tcp:50000", "tcp:50001"),
            call("-t", "phone", "shell", "aa start -a EntryAbility -b dev.harmonymirror.audio "
                 "--ps mode audio --pi port 50000 --ps cert +/8= --ps nonce " + NONCE),
            call("-t", "phone", "fport", "rm", "tcp:50000", "tcp:50001")])

    def test_wrong_audio_protocol_releases_only_its_own_reverse_tunnel(self):
        self.feed(NONCE.encode() + b"HMA2invalid")
        with self.assertRaisesRegex(RuntimeError, "协议"):
            bridge.audio("phone")
        self.assertEqual(self.output, b"READY\n")
        self.assertEqual(bridge.hdc.call_args, call("-t", "phone", "fport", "rm", "tcp:50000", "tcp:50001"))

    def test_partial_audio_header_cannot_hold_the_reverse_port_indefinitely(self):
        self.feed(NONCE.encode() + b"HM")
        with self.assertRaisesRegex(RuntimeError, "超时"):
            bridge.audio("phone")
        self.assertEqual(self.output, b"READY\n")
        self.assertEqual(bridge.hdc.call_args, call("-t", "phone", "fport", "rm", "tcp:50000", "tcp:50001"))

    def test_audio_request_timeout_without_a_client(self):
        self.feed(accept=False)
        with self.assertRaisesRegex(RuntimeError, "超时"):
            bridge.audio("phone")
        self.listener.accept.assert_not_called()
        self.assertEqual(bridge.hdc.call_args, call("-t", "phone", "fport", "rm", "tcp:50000", "tcp:50001"))

    def test_handshake_and_consent_share_one_deadline(self):
        self.feed()
        # Handshake takes 115 seconds. Consent reaches the original 120 second cutoff.
        self.client.do_handshake.side_effect = lambda: setattr(bridge.time.monotonic, "return_value", 115)

        def nonce(size):
            bridge.time.monotonic.return_value = 120
            return NONCE.encode()

        self.client.recv.side_effect = nonce
        with self.assertRaisesRegex(RuntimeError, "超时"):
            bridge.audio("phone")
        self.client.recv.assert_called_once_with(32)

    def test_stalled_handshake_is_cancellable(self):
        self.feed()
        self.client.do_handshake.side_effect = ssl.SSLWantReadError()
        with patch.object(bridge, "cancelled", side_effect=[False, False, False, False, True]):
            with self.assertRaises(BrokenPipeError):
                bridge.audio("phone")
        self.client.do_handshake.assert_called_once()
        self.client.recv.assert_not_called()
        self.assertEqual(bridge.hdc.call_args, call("-t", "phone", "fport", "rm", "tcp:50000", "tcp:50001"))

    def test_occupied_audio_port_is_not_removed_and_never_signals_ready(self):
        bridge.hdc.side_effect = ["[Fail]TCP Port listen failed at 50000"]
        with self.assertRaisesRegex(RuntimeError, "音频"):
            bridge.audio("phone")
        bridge.hdc.assert_called_once_with("-t", "phone", "rport", "tcp:50000", "tcp:50001")
        bridge.os.write.assert_not_called()

    def test_hevc_forwards_dimensions_packets_and_rotation_across_arbitrary_reads(self):
        rotated = b"HMV1" + struct.pack(">II", 2232, 3184)
        self.feed(NONCE.encode(), b"H", DISPLAY[1:9], DISPLAY[9:] + VPS[:2], VPS[2:] + PICTURE + rotated[:6],
                  rotated[6:] + PICTURE)
        bridge.hdc.side_effect = ["phone USB Connected", "result:OK", "Start ability successfully.", "OK"]
        with self.assertRaisesRegex(RuntimeError, "断开"):
            bridge.cli(["--hevc"])
        self.assertEqual(self.output, b"phone\n" + DISPLAY[4:] + VPS + PICTURE + rotated + PICTURE)
        bridge.ensure_installed.assert_called_once_with(
            bridge.hdc, ("-t", "phone"), bridge.RESOURCES / "AudioCompanion.hap")
        self.listener.bind.assert_called_once_with(("127.0.0.1", 0))
        self.assertEqual(bridge.hdc.call_args_list, [
            call("list", "targets", "-v"),
            call("-t", "phone", "rport", "tcp:50000", "tcp:50001"),
            call("-t", "phone", "shell", "aa start -a EntryAbility -b dev.harmonymirror.audio "
                 "--ps mode hevc --pi port 50000 --ps cert +/8= --ps nonce " + NONCE),
            call("-t", "phone", "fport", "rm", "tcp:50000", "tcp:50001")])

    def test_hevc_wifi_uses_selected_hap_and_unwinds_on_missing_picture(self):
        address = "192.168.1.9:52001"
        hap = "/tmp/测试 文件.hap"
        self.feed(NONCE.encode(), DISPLAY + VPS + PICTURE[:-1])
        bridge.hdc.side_effect = ["[Empty]", "Connect OK", address + " TCP Connected",
                                  "result:OK", "success", "OK", "OK"]
        with self.assertRaisesRegex(RuntimeError, "超时"):
            bridge.cli(["--hevc", address, "--hap", hap])
        bridge.ensure_installed.assert_called_once_with(bridge.hdc, ("-t", address), Path(hap))
        self.assertEqual(self.output, address.encode() + b"\n" + DISPLAY[4:] + VPS)
        self.assertEqual(bridge.hdc.call_args_list[-2:], [
            call("-t", address, "fport", "rm", "tcp:50000", "tcp:50001"),
            call("tconn", address, "-remove")])

    def test_hevc_rejects_invalid_headers_sizes_and_non_annex_b_data(self):
        for payload, error in [(b"HMA1", "协议"), (b"HMV1" + bytes(8), "尺寸"),
                               (DISPLAY + PICTURE + b"HMV1" + struct.pack(">II", 1, 16385), "尺寸"),
                               (DISPLAY + bytes(4), "长度"), (DISPLAY + b"\x01\0\0\x01", "长度"),
                               (DISPLAY + b"\0\0\0\x05abcde", "格式")]:
            with self.subTest(payload=payload), self.assertRaisesRegex(RuntimeError, error):
                self.feed(payload)
                bridge.receive_hevc(self.client, 120)

    def test_hevc_consent_timeout_releases_reverse_tunnel_without_accepting(self):
        self.feed(accept=False)
        bridge.hdc.side_effect = ["phone USB Connected", "result:OK", "success", "OK"]
        with self.assertRaisesRegex(RuntimeError, "超时"):
            bridge.cli(["--hevc"])
        self.listener.accept.assert_not_called()
        self.assertEqual(bridge.hdc.call_args, call("-t", "phone", "fport", "rm", "tcp:50000", "tcp:50001"))

    def test_missing_hevc_package_prompts_before_opening_a_tunnel(self):
        self.feed()
        bridge.hdc.side_effect = ["phone USB Connected"]
        bridge.ensure_installed.side_effect = RuntimeError("AUDIO_APP_REQUIRED")
        with self.assertRaisesRegex(RuntimeError, "^AUDIO_APP_REQUIRED$"):
            bridge.cli(["--hevc"])
        bridge.hdc.assert_called_once_with("list", "targets", "-v")
        bridge.os.write.assert_not_called()
