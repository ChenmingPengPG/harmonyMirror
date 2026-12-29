import sys
import unittest
from pathlib import Path
from unittest.mock import Mock, call

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Sources"))
import connection


ADDRESS = "192.168.1.28:35127"
PHONE = f"{ADDRESS}\t\tTCP\tConnected\tlocalhost\thdc\r\n"
OTHER = "serial USB Connected localhost hdc\n192.168.1.28:3512 TCP Connected localhost hdc\n"
LIST = call("list", "targets", "-v")
CONNECT = call("tconn", ADDRESS)
DISCONNECT = call("tconn", ADDRESS, "-remove")


class ConnectionTests(unittest.TestCase):
    def test_usb_does_not_change_existing_network_connections(self):
        hdc = Mock(return_value=OTHER + PHONE)
        with connection.device(hdc, "") as serial:
            self.assertEqual(serial, "serial")
        self.assertEqual(hdc.call_args_list, [LIST])

    def test_invalid_address_never_reaches_hdc(self):
        for value in (" ", "-remove", "phone:80", "::1:80", "10.0.0.256:10", "010.0.0.1:10",
                      "10.0.0.1", "10.0.0.1:0", "10.0.0.1:65536", "10.0.0.1:＋80",
                      ADDRESS + " -remove", ADDRESS + ";echo bad", ADDRESS + "\nother"):
            with self.subTest(value=value):
                hdc = Mock()
                with self.assertRaises(RuntimeError), connection.device(hdc, value):
                    self.fail("invalid address accepted")
                hdc.assert_not_called()

    def test_existing_exact_connection_is_reused_and_left_intact(self):
        hdc = Mock(return_value=OTHER + PHONE)
        with connection.device(hdc, " " + ADDRESS + " ") as serial:
            self.assertEqual(serial, ADDRESS)
        self.assertEqual(hdc.call_args_list, [LIST])

    def test_another_client_connecting_during_setup_keeps_its_session(self):
        hdc = Mock(side_effect=[OTHER, "[Info]Target is connected, repeat operation", PHONE])
        with connection.device(hdc, ADDRESS) as serial:
            self.assertEqual(serial, ADDRESS)
        self.assertEqual(hdc.call_args_list, [LIST, CONNECT, LIST])

    def test_new_connection_lives_until_the_end_of_the_session(self):
        hdc = Mock(side_effect=[OTHER, "Connect OK\r\n", OTHER + PHONE, ""])
        with connection.device(hdc, ADDRESS) as serial:
            self.assertEqual(serial, ADDRESS)
            self.assertEqual(hdc.call_args_list, [LIST, CONNECT, LIST])
        self.assertEqual(hdc.call_args_list, [LIST, CONNECT, LIST, DISCONNECT])

    def test_stream_failure_still_releases_a_reconnected_offline_target(self):
        hdc = Mock(side_effect=[PHONE.replace("Connected", "Offline"), "Connect OK", PHONE, ""])
        with self.assertRaisesRegex(RuntimeError, "stream error"), connection.device(hdc, ADDRESS):
            raise RuntimeError("stream error")
        self.assertEqual(hdc.call_args_list, [LIST, CONNECT, LIST, DISCONNECT])

    def test_unconfirmed_connection_is_never_removed(self):
        for response in ("[Fail]Connect failed", "", "[Fail]Connect OK", RuntimeError("timeout")):
            with self.subTest(response=response):
                hdc = Mock(side_effect=[OTHER, response])
                with self.assertRaises(RuntimeError), connection.device(hdc, ADDRESS):
                    self.fail("unconfirmed connection accepted")
                self.assertEqual(hdc.call_args_list, [LIST, CONNECT])

    def test_success_text_alone_cannot_authorize_the_wrong_phone(self):
        for listing in (OTHER, PHONE * 2, PHONE.replace("TCP", "USB"),
                        PHONE.replace("Connected", "Unauthorized"), PHONE.replace("Connected", "Offline")):
            with self.subTest(listing=listing):
                hdc = Mock(side_effect=["[Empty]", "Connect OK", listing, ""])
                with self.assertRaises(RuntimeError), connection.device(hdc, ADDRESS):
                    self.fail("target must be unique, authorized and connected over TCP")
                self.assertEqual(hdc.call_args_list, [LIST, CONNECT, LIST, DISCONNECT])
