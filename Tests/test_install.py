import subprocess
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "Sources"), str(ROOT / "scripts")]
import bridge
import dependencies


class InstallTests(unittest.TestCase):
    def test_downloads_fail_closed_before_unpacking(self):
        with patch.object(subprocess, "check_output", return_value=b"not the official package"):
            with self.assertRaises(SystemExit):
                dependencies.download(dependencies.WHEEL, dependencies.WHEEL_SHA)
            for name, span, sha, *_ in dependencies.PACKAGES.values():
                with self.assertRaises(SystemExit):
                    dependencies.download(dependencies.SDK + name, sha, span)

    def test_installer_and_runtime_expect_the_same_device_component(self):
        self.assertEqual(bridge.AGENT_SHA256, dependencies.AGENT_SHA)

    def run_session(self, busy=False):
        commands = []
        name = "hm_test.so"
        command = f"uitest start-daemon singleness --extension-name {name}" + bridge.OPTIONS

        def fake(*args):
            commands.append(args)
            if args[0] == "list":
                return "unit USB Connected localhost hdc"
            if args[-1].startswith("param get"):
                return "arm64-v8a"
            if args[-1].startswith("sha256sum"):
                return dependencies.AGENT_SHA + "  /data/local/tmp/" + name
            if args[-1] == "ps -ef":
                if busy:
                    return "shell 21 1 0 12:00:00 ? 0:00 uitest start-daemon singleness"
                if any(c[-1] == command for c in commands):
                    return "shell 42 1 0 12:00:00 ? 0:00 " + command
            if "fport" in args:
                return "Forwardport result:OK"
            return ""

        with patch.object(bridge, "cancelled", return_value=False), patch.object(bridge, "hdc", side_effect=fake), patch.object(bridge, "AGENT") as agent, \
                patch.object(bridge.hashlib, "sha256") as sha, patch.object(bridge.secrets, "token_hex", return_value="test"), \
                patch.object(bridge, "stream", side_effect=RuntimeError("stream stopped")):
            agent.is_file.return_value = True
            sha.return_value.hexdigest.return_value = dependencies.AGENT_SHA
            with self.assertRaisesRegex(RuntimeError, "正被使用" if busy else "stream stopped"):
                bridge.main()
        return commands

    def test_existing_automation_is_untouched(self):
        commands = self.run_session(busy=True)
        self.assertFalse(any("file" in c or "fport" in c or "kill" in c[-1] for c in commands))

    def test_failed_stream_releases_its_own_forward_and_extension(self):
        commands = self.run_session()
        add, remove = [c for c in commands if "fport" in c]
        self.assertEqual(remove, add[:3] + ("rm",) + add[3:])
        self.assertTrue(any("kill -9 42" in c[-1] and "hm_test.so" in c[-1] for c in commands))
        self.assertIn("rm -f /data/local/tmp/hm_test.so", [c[-1] for c in commands])
        self.assertNotIn("/data/local/tmp/agent.so", str(commands))
