"""Local fixture tests; these do not build APKs or verify real APK signatures."""
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("package_android_apk", Path(__file__).with_name("package_android_apk.py"))
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
PIN = "ab" * 32


def manifest(mode="release", **overrides):
    values = dict(package=module.PACKAGES[mode], label=module.LABELS[mode], debuggable="true" if mode == "debug" else "false", version="0.1.1", code="101")
    values.update(overrides)
    return (f'<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="{values["package"]}" android:versionName="{values["version"]}" android:versionCode="{values["code"]}">'
            f'<application android:label="{values["label"]}" android:debuggable="{values["debuggable"]}"/></manifest>')


def signature(pin=PIN, name="MolStr Release"):
    return f"Signer #1 certificate DN: CN={name}, O=Example\nSigner #1 certificate SHA-256 digest: {pin}\n"


class ArtifactChecks(unittest.TestCase):
    def test_channels_have_expected_ids_and_labels(self):
        for mode in module.PACKAGES:
            self.assertEqual(module.inspect_manifest(manifest(mode), mode)["package_id"], module.PACKAGES[mode])

    def test_wrong_package_and_unresolved_label_rejected(self):
        for values in [{"package": "com.rizful.molstr.debug"}, {"label": "MolStr Dev"}, {"label": "@string/app_name"}, {"label": "${appLabel}"}]:
            with self.subTest(values=values), self.assertRaises(ValueError):
                module.inspect_manifest(manifest(**values), "release")

    def test_debuggable_release_and_nondebug_debug_rejected(self):
        for mode, value in [("release", "true"), ("debug", "false"), ("release", "invalid")]:
            with self.subTest(mode=mode, value=value), self.assertRaises(ValueError):
                module.inspect_manifest(manifest(mode, debuggable=value), mode)

    def test_bad_versions_rejected(self):
        for values in [{"version": "../evil"}, {"version": "1.2"}, {"code": "100"}, {"code": "0"}, {"code": "2100000000"}, {"code": "-1"}]:
            with self.subTest(values=values), self.assertRaises(ValueError):
                module.inspect_manifest(manifest(**values), "release")

    def test_missing_application_rejected(self):
        with self.assertRaises(ValueError):
            module.inspect_manifest('<manifest package="com.rizful.molstr"/>', "release")

    def test_release_requires_independent_pin(self):
        with self.assertRaises(ValueError):
            module.inspect_signature(signature(), "release")

    def test_pin_format_and_mismatch(self):
        for pin in ["bad", "cd" * 32]:
            with self.subTest(pin=pin), self.assertRaises(ValueError):
                module.inspect_signature(signature(), "release", pin)

    def test_normalized_pin_matches(self):
        self.assertEqual(module.inspect_signature(signature(), "release", ":".join(["AB"] * 32)), PIN)

    def test_android_debug_subject_rejected_even_if_pin_matches(self):
        with self.assertRaises(ValueError):
            module.inspect_signature(signature(name="Android Debug"), "release", PIN)

    def test_no_or_multiple_signers_rejected(self):
        for text in ["no certificate", signature() + signature().replace("#1", "#2")]:
            with self.subTest(text=text), self.assertRaises(ValueError):
                module.inspect_signature(text, "release", PIN)

    def test_development_certificate_may_be_debug(self):
        self.assertEqual(module.inspect_signature(signature(name="Android Debug"), "debug"), PIN)

    def test_dirty_checkout_rejected(self):
        with patch.object(module, "run", return_value=" M changed.dart"), self.assertRaises(ValueError):
            module.main(["--mode", "debug", "--apk", "not-needed.apk", "--output-dir", "not-created"])

    def test_missing_release_pin_rejected_before_any_tool(self):
        with patch.object(module, "run") as run, self.assertRaises(ValueError):
            module.main(["--mode", "release", "--apk", "not-needed.apk", "--output-dir", "not-created"])
        run.assert_not_called()

    def test_export_uses_verified_snapshot_and_refuses_overwrite(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            apk = root / "source.apk"
            apk.write_bytes(b"local fixture, not an APK")
            responses = ["", "a" * 40 + "\n", manifest("debug"), signature(name="Android Debug"), "", "a" * 40]
            args = ["--mode", "debug", "--apk", str(apk), "--output-dir", str(root / "exports")]
            with patch.object(module, "run", side_effect=responses):
                module.main(args)
            exported = list((root / "exports").glob("*/*.apk"))
            self.assertEqual(len(exported), 1)
            self.assertEqual(exported[0].read_bytes(), apk.read_bytes())
            metadata = json.loads((exported[0].parent / "artifact.json").read_text())
            self.assertEqual(metadata["channel"], "debug")
            self.assertEqual(metadata["source_commit"], "a" * 40)
            with patch.object(module, "run", side_effect=responses), self.assertRaises(FileExistsError):
                module.main(args)
            self.assertEqual(exported[0].read_bytes(), apk.read_bytes())

    def test_source_rechecked_before_export(self):
        for final_status, final_head in [(" M changed.dart", "a" * 40),
                                         ("", "b" * 40), ("", "not-a-commit")]:
            with self.subTest(status=final_status, head=final_head), tempfile.TemporaryDirectory() as temp:
                root = Path(temp)
                apk = root / "input.apk"
                apk.write_bytes(b"fixture, not an APK")
                responses = ["", "a" * 40, manifest("debug"), signature(name="Android Debug"), final_status, final_head]
                with patch.object(module, "run", side_effect=responses), self.assertRaises(ValueError):
                    module.main(["--mode", "debug", "--apk", str(apk), "--output-dir", str(root / "out")])
                self.assertFalse(list((root / "out").rglob("*.apk")))
                self.assertFalse(list((root / "out").rglob("artifact.json")))

    def test_wrong_channel_never_exports_an_apk(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            apk = root / "input.apk"
            apk.write_bytes(b"fixture")
            with patch.object(module, "run", side_effect=["", "a" * 40, manifest("debug")]), self.assertRaises(ValueError):
                module.main(["--mode", "release", "--apk", str(apk), "--output-dir", str(root / "out"), "--expected-cert-sha256", PIN])
            self.assertFalse(list((root / "out").rglob("*.apk")))


if __name__ == "__main__":
    unittest.main()
