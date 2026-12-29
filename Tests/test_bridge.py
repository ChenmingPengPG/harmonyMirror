import struct
import sys
import unittest
from base64 import b64decode
from pathlib import Path
from unittest.mock import call, patch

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


class StreamTests(unittest.TestCase):
    def setUp(self):
        # No real curl, HDC, network, clock or file descriptors.
        for name in ("subprocess", "socket", "hdc", "os", "select", "time", "ensure_installed"):
            mock = patch.object(bridge, name)
            mock.start()
            self.addCleanup(mock.stop)
        self.process = bridge.subprocess.Popen.return_value.__enter__.return_value
        self.process.poll.return_value = None
        self.listener = bridge.socket.socket.return_value.__enter__.return_value
        self.listener.getsockname.return_value = ("127.0.0.1", 50001)
        bridge.hdc.return_value = "Forwardport result:OK"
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
        self.feed(b"H", b"MA", b"1\0\x01", b"\x02\x03")
        bridge.audio("phone")
        self.listener.bind.assert_called_once_with(("127.0.0.1", 0))
        self.assertEqual(self.output, b"READY\n\0\x01\x02\x03")
        self.assertEqual(bridge.hdc.call_args_list, [
            call("-t", "phone", "rport", "tcp:39281", "tcp:50001"),
            call("-t", "phone", "fport", "rm", "tcp:39281", "tcp:50001")])

    def test_wrong_audio_protocol_releases_only_its_own_reverse_tunnel(self):
        self.feed(b"HMA2invalid")
        with self.assertRaisesRegex(RuntimeError, "协议"):
            bridge.audio("phone")
        self.assertEqual(self.output, b"READY\n")
        self.assertEqual(bridge.hdc.call_args, call("-t", "phone", "fport", "rm", "tcp:39281", "tcp:50001"))

    def test_partial_audio_header_cannot_hold_the_reverse_port_indefinitely(self):
        self.feed(b"HM")
        with self.assertRaisesRegex(RuntimeError, "超时"):
            bridge.audio("phone")
        self.assertEqual(self.output, b"READY\n")
        self.assertEqual(bridge.hdc.call_args, call("-t", "phone", "fport", "rm", "tcp:39281", "tcp:50001"))

    def test_occupied_audio_port_is_not_removed_and_never_signals_ready(self):
        bridge.hdc.return_value = "[Fail]TCP Port listen failed at 39281"
        with self.assertRaisesRegex(RuntimeError, "音频"):
            bridge.audio("phone")
        bridge.hdc.assert_called_once_with("-t", "phone", "rport", "tcp:39281", "tcp:50001")
        bridge.os.write.assert_not_called()

    def test_hevc_forwards_dimensions_packets_and_rotation_across_arbitrary_reads(self):
        rotated = b"HMV1" + struct.pack(">II", 2232, 3184)
        self.feed(b"H", DISPLAY[1:9], DISPLAY[9:] + VPS[:2], VPS[2:] + PICTURE + rotated[:6],
                  rotated[6:] + PICTURE)
        bridge.hdc.side_effect = ["phone USB Connected", "result:OK", "Start ability successfully.", "OK"]
        bridge.cli(["--hevc"])
        self.assertEqual(self.output, b"phone\n" + DISPLAY[4:] + VPS + PICTURE + rotated + PICTURE)
        bridge.ensure_installed.assert_called_once_with(
            bridge.hdc, ("-t", "phone"), bridge.RESOURCES / "AudioCompanion.hap")
        self.listener.bind.assert_called_once_with(("127.0.0.1", 0))
        self.assertEqual(bridge.hdc.call_args_list, [
            call("list", "targets", "-v"),
            call("-t", "phone", "rport", "tcp:39282", "tcp:50001"),
            call("-t", "phone", "shell", "aa start -a EntryAbility -b dev.harmonymirror.audio --ps mode hevc"),
            call("-t", "phone", "fport", "rm", "tcp:39282", "tcp:50001")])

    def test_hevc_wifi_uses_selected_hap_and_unwinds_on_missing_picture(self):
        address = "192.168.1.9:52001"
        hap = "/tmp/测试 文件.hap"
        self.feed(DISPLAY + VPS + PICTURE[:-1])
        bridge.hdc.side_effect = ["[Empty]", "Connect OK", address + " TCP Connected",
                                  "result:OK", "success", "OK", "OK"]
        with self.assertRaisesRegex(RuntimeError, "超时"):
            bridge.cli(["--hevc", address, "--hap", hap])
        bridge.ensure_installed.assert_called_once_with(bridge.hdc, ("-t", address), Path(hap))
        self.assertEqual(self.output, address.encode() + b"\n" + DISPLAY[4:] + VPS)
        self.assertEqual(bridge.hdc.call_args_list[-2:], [
            call("-t", address, "fport", "rm", "tcp:39282", "tcp:50001"),
            call("tconn", address, "-remove")])

    def test_hevc_rejects_invalid_headers_sizes_and_non_annex_b_data(self):
        for payload, error in [(b"HMA1", "协议"), (b"HMV1" + bytes(8), "尺寸"),
                               (DISPLAY + PICTURE + b"HMV1" + struct.pack(">II", 1, 16385), "尺寸"),
                               (DISPLAY + bytes(4), "长度"), (DISPLAY + b"\x01\0\0\x01", "长度"),
                               (DISPLAY + b"\0\0\0\x05abcde", "格式")]:
            with self.subTest(payload=payload), self.assertRaisesRegex(RuntimeError, error):
                self.feed(payload)
                bridge.receive_hevc(self.process.stdout, 120)

    def test_hevc_consent_timeout_releases_reverse_tunnel_without_accepting(self):
        self.feed(accept=False)
        bridge.hdc.side_effect = ["phone USB Connected", "result:OK", "success", "OK"]
        with self.assertRaisesRegex(RuntimeError, "超时"):
            bridge.cli(["--hevc"])
        self.listener.accept.assert_not_called()
        self.assertEqual(bridge.hdc.call_args, call("-t", "phone", "fport", "rm", "tcp:39282", "tcp:50001"))

    def test_missing_hevc_package_prompts_before_opening_a_tunnel(self):
        self.feed()
        bridge.hdc.return_value = "phone USB Connected"
        bridge.ensure_installed.side_effect = RuntimeError("AUDIO_APP_REQUIRED")
        with self.assertRaisesRegex(RuntimeError, "^AUDIO_APP_REQUIRED$"):
            bridge.cli(["--hevc"])
        bridge.hdc.assert_called_once_with("list", "targets", "-v")
        bridge.os.write.assert_not_called()
