import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import Mock, call
from zipfile import ZipFile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Sources"))
import companion


TARGET = ("-t", "192.168.1.11:52001")
QUERY = call(*TARGET, "shell", "bm dump -n " + companion.BUNDLE)
PRESENT = companion.BUNDLE + ":\n{}"
MISSING = "error: failed to get information"


class CompanionTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name).resolve() / "音频 测试.hap"
        self.manifest = json.loads((Path(__file__).resolve().parents[1] /
                                    "AudioCompanion/entry/src/main/module.json5").read_text())
        self.manifest.update(json.loads((Path(__file__).resolve().parents[1] /
                                         "AudioCompanion/AppScope/app.json5").read_text()))

    def pack(self):
        # The fixture is not signed. The phone, never our installer, validates signatures.
        with ZipFile(self.path, "w") as archive:
            archive.writestr("module.json", json.dumps(self.manifest))

    def test_no_reinstall_or_overwrite_when_present(self):
        hdc = Mock(return_value=PRESENT)
        companion.ensure_installed(hdc, TARGET, self.path)
        self.assertEqual(hdc.call_args_list, [QUERY])

    def test_missing_package_requests_file_instead_of_installing_anything(self):
        hdc = Mock(return_value=MISSING)
        with self.assertRaisesRegex(RuntimeError, "AUDIO_APP_REQUIRED"):
            companion.ensure_installed(hdc, TARGET, self.path)
        self.assertEqual(hdc.call_args_list, [QUERY])

    def test_only_selected_device_gets_package_and_must_confirm_install(self):
        self.pack()
        hdc = Mock(side_effect=[MISSING, "result:OK", PRESENT])
        companion.ensure_installed(hdc, TARGET, self.path)
        self.assertEqual(hdc.call_args_list, [QUERY, call(*TARGET, "install", str(self.path)), QUERY])
        hdc = Mock(side_effect=[MISSING, "result:OK", MISSING])
        with self.assertRaisesRegex(RuntimeError, "签名"):
            companion.ensure_installed(hdc, TARGET, self.path)

    def test_rejects_unexpected_application_or_microphone_before_transfer(self):
        self.manifest["app"]["bundleName"] = "unexpected"
        hdc = Mock(return_value=MISSING)
        for _ in range(2):
            self.pack()
            with self.assertRaisesRegex(RuntimeError, "包名"):
                companion.ensure_installed(hdc, TARGET, self.path)
            self.manifest["app"]["bundleName"] = companion.BUNDLE
            self.manifest["module"]["requestPermissions"].append({"name": "ohos.permission.MICROPHONE"})
        self.assertEqual(hdc.call_args_list, [QUERY, QUERY])
