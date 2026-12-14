"""component_list.py and docs/engine/NA-01/components.tsv (consistency should 1, REVIEW-2422811ae-5cb4afe59):
the one reviewed list of components both gates read. The reader refuses a file it cannot read
cleanly, and the file agrees with the records of the builds it was reviewed on and with engine
patch tab/124."""
import importlib.util
import json
from pathlib import Path
import re
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[3]
spec = importlib.util.spec_from_file_location("component_list", HERE.parent / "component_list.py")
component_list = importlib.util.module_from_spec(spec)
spec.loader.exec_module(component_list)

HEADER = "# name\tid\tfolder\tstatus\tfinding\n"
GOOD = "CRLSet\thfnkpimlhhgieaddgfemjhofmfblmnib\tCertificateRevocation\tallowed\tR-2\n"


class ReaderTests(unittest.TestCase):
    def read(self, text):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        path = Path(temp.name) / "components.tsv"
        path.write_text(text)
        return component_list.load(path)

    def test_a_good_file_reads(self):
        rows = self.read("# a comment line\n" + HEADER + GOOD + "\n"
                         "WASM TTS Engine\tbjbcblmdcnggnibecjikpoljcgkbgphl\tWasmTtsEngine\trefused\tNA-05\n")
        self.assertEqual([row["name"] for row in rows], ["CRLSet", "WASM TTS Engine"])
        self.assertEqual(component_list.allowed(rows), frozenset({"CRLSet"}))
        self.assertEqual(component_list.refused(rows),
                         {"WASM TTS Engine": {"id": "bjbcblmdcnggnibecjikpoljcgkbgphl", "folder": "WasmTtsEngine", "finding": "NA-05"}})
        self.assertEqual(component_list.by_name(rows, "CRLSet")["folder"], "CertificateRevocation")
        with self.assertRaises(KeyError):
            component_list.by_name(rows, "Nothing")

    def test_a_file_that_does_not_read_cleanly_stops_the_gate(self):
        """A gate on a wrong list proves nothing, so each of these is an error, not a skipped row."""
        cases = {
            "no header": GOOD,
            "another header": "# name\tid\tstatus\n" + GOOD,
            "a short row": HEADER + "CRLSet\thfnkpimlhhgieaddgfemjhofmfblmnib\tCertificateRevocation\tallowed\n",
            "a long row": HEADER + GOOD.rstrip("\n") + "\textra\n",
            "an unknown status": HEADER + GOOD.replace("allowed", "maybe"),
            "an id with a letter past p": HEADER + GOOD.replace("hfnkpimlhhgieaddgfemjhofmfblmnib", "zfnkpimlhhgieaddgfemjhofmfblmnib"),
            "a short id": HEADER + GOOD.replace("hfnkpimlhhgieaddgfemjhofmfblmnib", "hfnkpiml"),
            "no folder": HEADER + GOOD.replace("CertificateRevocation", ""),
            "no finding": HEADER + GOOD.replace("R-2", ""),
            "a name twice": HEADER + GOOD + GOOD.replace("hfnkpimlhhgieaddgfemjhofmfblmnib", "a" * 32).replace("CertificateRevocation", "X"),
            "an id twice": HEADER + GOOD + GOOD.replace("CRLSet", "Other").replace("CertificateRevocation", "X"),
            "a folder twice": HEADER + GOOD + GOOD.replace("CRLSet", "Other").replace("hfnkpimlhhgieaddgfemjhofmfblmnib", "a" * 32),
            "no row": HEADER,
        }
        for case, text in cases.items():
            with self.assertRaises(ValueError, msg=case):
                self.read(text)


class ListTests(unittest.TestCase):
    """The committed list, against what it records."""
    ROWS = component_list.load()

    def test_it_is_the_reviewed_file_beside_the_country_list(self):
        self.assertEqual(component_list.PATH, REPO / "docs/engine/NA-01/components.tsv")
        self.assertTrue((REPO / "docs/engine/NA-01/country-features.tsv").is_file())

    def test_every_component_of_the_160_build_is_ruled_on_with_its_id(self):
        """The 17 the 160.0.8195.20 engine registered before tab/124 (docs/engine/BUMP-160), each
        in the list with the id chrome://components showed."""
        record = json.loads((REPO / "docs/engine/BUMP-160/components-on-the-160-build.json").read_text())
        listed = {row["name"]: row["id"] for row in self.ROWS}
        for component in record["components"]:
            self.assertEqual(listed.get(component["name"]), component["id"], component["name"])

    def test_the_allowed_rows_are_what_the_tab_124_build_registers(self):
        record = json.loads((REPO / "docs/engine/NA-01/components-on-the-tab-124-build.json").read_text())
        self.assertEqual(component_list.allowed(self.ROWS), {component["name"] for component in record["components"]})
        self.assertEqual(sorted(component_list.refused(self.ROWS)), sorted(c["name"] for c in record["no_longer_registered"]))
        self.assertEqual(sorted(row["id"] for row in self.ROWS if row["status"] == "allowed"),
                         sorted(record["ids_named_in_the_update_check"]))

    def test_the_refused_folders_are_the_ones_tab_124_deletes(self):
        """DeleteOldComponents in engine patch tab/124 deletes these folders: the list and the patch
        must name the same ones, or the gate seeds folders the engine never deletes."""
        patch = (REPO / "engine/patches/tab/124-no-ai-components.patch").read_text()
        loop = patch[patch.index("+  for (const base::FilePath::StringType& dir : {"):]
        loop = loop[:loop.index("+       }) {")]
        deleted = re.findall(r'FILE_PATH_LITERAL\("([^"]+)"\)', loop)
        self.assertEqual(sorted(deleted), sorted(c["folder"] for c in component_list.refused(self.ROWS).values()))

    def test_each_refused_row_names_its_finding(self):
        for name, component in component_list.refused(self.ROWS).items():
            self.assertRegex(component["finding"], r"^NA-\d\d", name)


if __name__ == "__main__":
    unittest.main()
