import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
BUNDLE = "dev.harmonymirror.audio"


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="app test ")
        self.addCleanup(directory.cleanup)
        self.home = Path(directory.name).resolve()
        self.path = self.home / "投屏助手.app"
        self.meta = {"app": {"versionCode": 5, "versionName": "1.2.0", "bundleName": BUNDLE,
                             "debug": False, "buildMode": "release", "apiReleaseType": "Release"},
                     "module": {"name": "entry", "type": "entry", "deviceTypes": ["phone"],
                                "mainElement": "EntryAbility", "requestPermissions": [
                                    {"name": "ohos.permission.INTERNET"},
                                    {"name": "ohos.permission.KEEP_BACKGROUND_RUNNING"}]}}
        self.summary = {"app": {"bundleName": BUNDLE, "version": {"name": "1.2.0", "code": 5}},
                        "modules": [{"deviceType": ["phone"], "apiVersion": {"releaseType": "Release"},
                                     "distro": {"moduleType": "entry", "moduleName": "entry"}}]}
        jar = self.home / "sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar"
        jar.parent.mkdir(parents=True)
        jar.touch()
        # Simulate both SDK commands. No real developer accounts, devices or keys.
        java = self.home / "bin/java"
        java.parent.mkdir()
        java.write_text("""#!/bin/bash
set -eu
echo private-diagnostic >&2
[[ "$1" = -jar && -f "$2" && "$4" = -inFile ]]
if [[ "$3" = verify-app ]]; then
    [[ "$6" = -outCertChain && "$8" = -outProfile ]]
    kind=$APP
    if [[ "$5" = *.hap ]]; then kind=$HAP; fi
    case "$kind" in
        unsigned) echo 'Verify Hap failed, signature not found.'
                  echo 'No Hap Signing Block before ZIP Central Directory'; exit 1 ;;
        broken) echo 'Signature verify failed'; exit 1 ;;
    esac
    echo private-certificate > "$7"
    echo "$kind" > "$9"
else
    [[ "$3" = verify-profile && "$6" = -outFile ]]
    kind=$(cat "$5")
    printf '{"verifiedPassed":%s,"content":{"type":"%s","bundle-info":{"bundle-name":"%s"}}}' \
           "$PASSED" "$kind" "$BUNDLE" > "$7"
fi
""")
        java.chmod(0o700)
        self.pack()

    def pack(self, extra=False):
        pack = json.dumps({"summary": self.summary, "packages": [
            {"name": "entry-default", "moduleType": "entry", "deviceType": ["phone"]}]})
        data = io.BytesIO()
        with ZipFile(data, "w") as hap:
            hap.writestr("module.json", json.dumps(self.meta))
            hap.writestr("pack.info", pack)
        with ZipFile(self.path, "w") as archive:
            archive.writestr("pack.info", pack)
            archive.writestr("entry-default.hap", data.getvalue())
            if extra:
                archive.writestr("other.hap", data.getvalue())

    def check(self, expected, *flags, **settings):
        env = dict(PATH="/usr/bin:/bin", DEVECO_CLI_CLT_PATH=str(self.home), JAVA_HOME=str(self.home),
                   TMPDIR=str(self.home), APP="release", HAP="release", PASSED="true", BUNDLE=BUNDLE)
        env.update(settings)
        before = set(self.home.iterdir())
        result = subprocess.run([sys.executable, "-IB", ROOT / "scripts/check-release.py", self.path, *flags],
                                env=env, capture_output=True, text=True, timeout=10)
        self.assertEqual(set(self.home.iterdir()), before)
        self.assertNotIn("private-", result.stdout + result.stderr)
        self.assertNotIn("Traceback", result.stderr)
        self.assertEqual(result.returncode, expected, result.stderr)
        return result.stdout

    def test_unsigned_requires_explicit_preflight_and_never_claims_a_signature(self):
        options = dict(APP="unsigned", HAP="unsigned")
        self.check(1, **options)
        self.assertIn("未签名", self.check(0, "--allow-unsigned", **options))
        self.assertIn("发布签名本地校验通过", self.check(0))

    def test_hvigor_signs_the_app_and_appgallery_can_sign_the_payload(self):
        self.assertIn("发布签名本地校验通过", self.check(0, HAP="unsigned"))
        self.check(1, APP="unsigned", HAP="release")
        self.check(1, "--allow-unsigned", APP="unsigned", HAP="release")

    def test_preflight_does_not_bypass_broken_signatures_or_debug_profiles(self):
        for settings in (dict(APP="broken"), dict(HAP="broken"), dict(APP="debug"), dict(HAP="debug"),
                         dict(PASSED="false"), dict(BUNDLE="unexpected.app")):
            with self.subTest(settings=settings):
                self.check(1, "--allow-unsigned", **settings)

    def test_rejects_debug_or_beta_even_when_the_other_release_flags_are_set(self):
        for key, bad in (("debug", True), ("debug", "false"), ("buildMode", "debug"),
                         ("apiReleaseType", "Beta")):
            with self.subTest(key=key, bad=bad):
                old = self.meta["app"][key]
                self.meta["app"][key] = bad
                self.pack()
                self.check(1)
                self.meta["app"][key] = old

    def test_rejects_other_devices_unexpected_permissions_and_outdated_assistant(self):
        module = self.meta["module"]
        for key, bad in (("deviceTypes", ["tablet"]), ("type", "feature"), ("mainElement", "Other"),
                         ("requestPermissions", module["requestPermissions"] + [{"name": "ohos.permission.MICROPHONE"}])):
            with self.subTest(key=key):
                old = module[key]
                module[key] = bad
                self.pack()
                self.check(1)
                module[key] = old
        self.summary["app"]["version"]["code"] = self.meta["app"]["versionCode"] = 4
        self.pack()
        self.check(1)

    def test_rejects_corruption_extra_modules_and_inconsistent_metadata(self):
        self.path.write_bytes(b"not a zip")
        self.check(1, "--allow-unsigned")
        self.pack(extra=True)
        self.check(1)
        self.summary["app"]["version"]["code"] = 6
        self.pack()
        self.check(1)
        self.summary["app"]["version"]["code"] = 5
        self.meta["app"]["bundleName"] = "other.app"
        self.pack()
        self.check(1)
