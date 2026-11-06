import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import compare_apk


class CompareApkTest(unittest.TestCase):
    def apk(self, path, members):
        with zipfile.ZipFile(path, "w") as archive:
            for name, content in members.items():
                archive.writestr(name, content)

    def test_three_way_classification_and_inventory(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            paths = [root / f"{name}.apk" for name in ("target", "upstream", "candidate")]
            self.apk(paths[0], {"same": b"x", "changed": b"a", "gone": b"g"})
            self.apk(paths[1], {"same": b"x", "changed": b"b", "up-only": b"u"})
            self.apk(paths[2], {"same": b"x", "changed": b"a", "new": b"n"})
            inventories = {n: compare_apk.apk_inventory(p) for n, p in zip(
                ("target", "upstream", "candidate"), paths)}
            result = compare_apk.compare(inventories)
            rows = {row["path"]: row["comparisons"] for row in result["members"]}
            self.assertEqual(rows["changed"]["target_vs_upstream"], "changed")
            self.assertEqual(rows["gone"]["target_vs_candidate"], "removed")
            self.assertEqual(rows["new"]["target_vs_candidate"], "added")
            self.assertEqual(rows["same"]["target_vs_upstream"], "same")
            self.assertEqual(rows["up-only"]["target_vs_upstream"], "added")
            self.assertEqual(inventories["target"]["members"]["same"]["size"], 1)

    def test_domains(self):
        self.assertEqual(compare_apk.domain("classes2.dex"), "dex")
        self.assertEqual(compare_apk.domain("lib/arm64-v8a/libx.so"), "native")
        self.assertEqual(compare_apk.domain("AndroidManifest.xml"), "manifest")
        self.assertEqual(compare_apk.domain("META-INF/CERT.SF"), "signature")


if __name__ == "__main__":
    unittest.main()
