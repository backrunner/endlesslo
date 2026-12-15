import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
MANIFEST_SCRIPT = ROOT / "scripts/generate_update_manifest.py"
SET_VERSION_SCRIPT = ROOT / "scripts/set_version.py"


class UpdateManifestTests(unittest.TestCase):
    def test_manifest_describes_exact_final_dmg_and_signed_bundle_version(self):
        for version, channel in [("0.1.0", "stable"), ("0.2.0-beta.10", "beta")]:
            with self.subTest(version=version), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                app = root / "EndlessLo.app"
                (app / "Contents").mkdir(parents=True)
                with (app / "Contents/Info.plist").open("wb") as file:
                    plistlib.dump(
                        {
                            "EndlessLoReleaseVersion": version,
                            "CFBundleVersion": "5.2",
                            "CFBundleIdentifier": "studio.endlesslo.macos",
                            "LSMinimumSystemVersion": "14.0",
                        },
                        file,
                    )
                dmg = root / f"EndlessLo-{version}-arm64.dmg"
                dmg.write_bytes(b"final image bytes after stapling")
                output = root / "EndlessLo-update.json"
                subprocess.run(
                    [
                        sys.executable,
                        str(MANIFEST_SCRIPT),
                        str(app),
                        str(dmg),
                        "--team",
                        "ABCDEFGHIJ",
                        "--output",
                        str(output),
                    ],
                    check=True,
                    capture_output=True,
                )
                manifest = json.loads(output.read_text(encoding="utf-8"))
                self.assertEqual(manifest["schemaVersion"], 1)
                self.assertEqual(manifest["version"], version)
                self.assertEqual(manifest["channel"], channel)
                self.assertEqual(manifest["buildNumber"], "5.2")
                self.assertEqual(manifest["bundleIdentifier"], "studio.endlesslo.macos")
                self.assertEqual(manifest["teamIdentifier"], "ABCDEFGHIJ")
                self.assertEqual(manifest["minimumSystemVersion"], "14.0")
                self.assertEqual(manifest["architecture"], "arm64")
                self.assertEqual(manifest["fileName"], dmg.name)
                self.assertEqual(manifest["size"], dmg.stat().st_size)
                self.assertEqual(manifest["sha256"], hashlib.sha256(dmg.read_bytes()).hexdigest())

                # Reject mismatched DMG filename
                wrong = root / "EndlessLo-other-arm64.dmg"
                wrong.write_bytes(dmg.read_bytes())
                result = subprocess.run(
                    [
                        sys.executable,
                        str(MANIFEST_SCRIPT),
                        str(app),
                        str(wrong),
                        "--team",
                        "ABCDEFGHIJ",
                        "--output",
                        str(output),
                    ],
                    capture_output=True,
                )
                self.assertNotEqual(result.returncode, 0)

                # Reject invalid Team ID
                bad_team = subprocess.run(
                    [
                        sys.executable,
                        str(MANIFEST_SCRIPT),
                        str(app),
                        str(dmg),
                        "--team",
                        "short",
                        "--output",
                        str(output),
                    ],
                    capture_output=True,
                )
                self.assertNotEqual(bad_team.returncode, 0)

    def test_set_version_stamps_workspace_cargo_toml(self):
        with tempfile.TemporaryDirectory() as directory:
            cargo = Path(directory) / "Cargo.toml"
            cargo.write_text(
                '[workspace]\nmembers = ["crates/endlesslo-core"]\n\n[workspace.package]\nversion = "0.1.0"\nedition = "2021"\n',
                encoding="utf-8",
            )
            subprocess.run(
                [sys.executable, str(SET_VERSION_SCRIPT), "0.3.0-beta.2", "--cargo-toml", str(cargo)],
                check=True,
                capture_output=True,
            )
            self.assertIn('version = "0.3.0-beta.2"', cargo.read_text(encoding="utf-8"))

            bad = subprocess.run(
                [sys.executable, str(SET_VERSION_SCRIPT), "v0.3.0", "--cargo-toml", str(cargo)],
                capture_output=True,
            )
            self.assertNotEqual(bad.returncode, 0)


if __name__ == "__main__":
    unittest.main()
