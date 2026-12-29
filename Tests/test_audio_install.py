from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
USB = "one USB Connected localhost hdc"
WIFI = "192.168.1.2:5555 TCP Connected localhost hdc"
TEAMS = "Id    Name\n----  ----\n123   Test"
HAP = "entry/build/default/outputs/default/entry-default-signed.hap"


class AudioInstallTests(unittest.TestCase):
    def invoke(self, targets=USB, **options):
        directory = tempfile.TemporaryDirectory(prefix="audio test ")
        self.addCleanup(directory.cleanup)
        home = Path(directory.name).resolve()
        build = home / "build"
        build.mkdir()
        tools = home / "bin"
        tools.mkdir()
        (tools / "version.txt").write_text("26.0.0")
        (home / "events").touch()

        def stub(name, body):
            path = tools / name
            path.write_text("#!/bin/bash\nset -eu\n" + body + "\n")
            path.chmod(0o700)

        # Redirect the one absolute macOS tool lookup in a disposable checkout.
        (home / "scripts").mkdir()
        script = (ROOT / "scripts/sign-audio.sh").read_text()
        (home / "scripts/sign-audio.sh").write_text(script.replace("/usr/libexec/java_home", "java_home"))
        source = home / "AudioCompanion"
        for name in ("AppScope", "hvigor", "entry/src"):
            (source / name).mkdir(parents=True)
        for folder in (source, source / "entry"):
            for name in ("build-profile.json5", "hvigorfile.ts", "oh-package.json5"):
                (folder / name).write_text("original")

        stub("java_home", 'echo "$HOME/jdk"')
        stub("node", '[[ "$1" == -e ]]')
        stub("hdc", """
[[ "$*" == "list targets -v" ]]
if [[ -s "$HOME/events" ]]; then echo "$AFTER"; else echo "$TARGETS"; fi
""")
        stub("npm", """
[[ "$1" == install && "$2" == --prefix && "$3" == "$HOME/build" ]]
mkdir -p "$3/node_modules/.bin"
cp "$HOME/bin/fake-cli" "$3/node_modules/.bin/devecocli"
""")
        stub("fake-cli", """
echo "$*" >> "$HOME/events"
case "$*" in
    "auth login") exit 0 ;;
    "auth team list") echo "$TEAMS"; exit 0 ;;
esac
[[ "$PWD" == "$HOME/build/AudioCompanion" ]]
case "$1" in
    signature) echo signed > build-profile.json5; exit "$SIGN_STATUS" ;;
    build) mkdir -p "$(dirname "$HAP")"; echo signed > "$HAP" ;;
    *) exit 2 ;;
esac
""")
        env = dict(HOME=str(home), PATH=f"{tools}:/usr/bin:/bin", DEVECO_CLI_CLT_PATH=str(tools),
                   TARGETS=targets, AFTER=targets, SIGN_STATUS="0", TEAMS=TEAMS, HAP=HAP)
        env.update(options)
        result = subprocess.run(["/bin/bash", "scripts/sign-audio.sh", str(build), str(tools / "hdc")],
                                cwd=home, env=env, capture_output=True, text=True, timeout=15)
        events = (home / "events").read_text()
        self.assertNotIn("--force", events)
        self.assertEqual((source / "build-profile.json5").read_text(), "original")
        self.assertEqual((build / "AudioCompanion" / HAP).is_file(), result.returncode == 0)
        return result, events

    def test_only_staged_copy_is_signed_and_built(self):
        result, events = self.invoke()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("signature generate --product default --type debug --team-id 123", events)
        self.assertIn("build --product default --modules entry", events)

    def test_refuse_wireless_and_extra_devices_before_login(self):
        for targets in (WIFI, USB + "\n" + WIFI, USB + "\n" + USB.replace("one", "two")):
            with self.subTest(targets=targets):
                result, events = self.invoke(targets)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(events, "")

    def test_device_change_or_ambiguous_team_blocks_signing(self):
        for options in (dict(AFTER=USB.replace("one", "two")), dict(TEAMS=TEAMS + "\n456   Other")):
            with self.subTest(options=options):
                result, events = self.invoke(**options)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("auth login", events)
                self.assertNotIn("signature", events)

    def test_failed_signing_never_builds(self):
        result, events = self.invoke(SIGN_STATUS="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("signature generate", events)
        self.assertNotIn("build", events)
