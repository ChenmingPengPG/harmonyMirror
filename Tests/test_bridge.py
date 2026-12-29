import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Sources"))
import bridge


class DeviceTests(unittest.TestCase):
    def test_only_authorized_usb_device_is_selected(self):
        other = "wifi TCP Connected localhost hdc\nlocked USB Unauthorized localhost hdc\n"
        phone = "mobile\tUSB\tConnected\tlocalhost\thdc\r\n"
        self.assertEqual(bridge.select_device(other + phone), "mobile")
        for listing in ("[Empty]", other, phone + "second USB Connected localhost hdc"):
            with self.subTest(listing=listing), self.assertRaises(RuntimeError):
                bridge.select_device(listing)


class StreamTests(unittest.TestCase):
    def receive(self, *chunks):
        # Drive the same select loop without using real USB, sockets or terminal descriptors.
        with patch.object(bridge, "socket") as net, patch.object(bridge, "os") as io, \
                patch.object(bridge, "select") as poll, patch.object(bridge, "time") as clock:
            phone = net.create_connection.return_value.__enter__.return_value
            phone.recv.side_effect = chunks
            clock.monotonic.return_value = 0
            io.read.return_value = b""
            output = bytearray()

            def write(fd, data):
                self.assertEqual(fd, 1)
                output.extend(data[:5])  # A short pipe write must not lose any bytes.
                return min(len(data), 5)

            def events(readers, writers, errors, timeout):
                self.assertLess(poll.select.call_count, 100, "stream failed to stop")
                if writers:
                    return [], writers, []
                if phone.recv.call_count < len(chunks):
                    return [phone], [], []
                if clock.monotonic.return_value == 0:
                    clock.monotonic.return_value = 2
                    return [], [], []  # No screen changes, longer than the first-frame deadline.
                self.assertIn(0, readers)
                return [0], [], []  # The Mac window closed.

            io.write.side_effect = write
            poll.select.side_effect = events
            bridge.stream(12345, timeout=0.2)
            self.assertTrue(io.read.called, "a static screen should wait for the parent to close")
            return bytes(output)

    def test_fragmented_and_coalesced_frames_survive_idle_until_window_closes(self):
        first = b"\xff\xd8\xffabc\xff\xd9"
        second = b"\xff\xd8\xffxyz123\xff\xd9"
        result = self.receive(b'{"res', b'ult":true}\n\xff', first[1:-1], b"\xd9\n" + second)
        expected = b"".join(len(f).to_bytes(4, "big") + f for f in (first, second))
        self.assertEqual(result, expected)

    def test_acknowledgement_without_a_complete_frame_must_time_out(self):
        with self.assertRaises(RuntimeError):
            self.receive(b'{"result":true}\n\xff\xd8\xffpartial')
