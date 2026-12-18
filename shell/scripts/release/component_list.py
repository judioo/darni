"""The reviewed list of the release engine's components: docs/engine/NA-01/components.tsv.

One row per component, tab-separated: name (as chrome://components shows it), id (what an update
request names), folder (where the updater installs it, in the user data folder), status (allowed or
refused) and finding. Security edits the file at a pin; the two gates read it through this module,
loaded by path (they run under python3 -I):

  release/check-no-ai-components.py      fails on a component chrome://components lists that is
                                         not allowed (a refused one by name)
  check-component-update-egress.py       fails on an update request that names a refused id

A file that does not read cleanly stops both: a gate on a wrong list proves nothing.
"""
import re
from pathlib import Path

PATH = Path(__file__).resolve().parents[3] / "docs/engine/NA-01/components.tsv"
COLUMNS = ("name", "id", "folder", "status", "finding")
STATUSES = ("allowed", "refused")
COMPONENT_ID = re.compile(r"[a-p]{32}")


def load(path=PATH):
    """The rows of the file, in order: a list of dicts with COLUMNS as keys. Raises ValueError on
    anything malformed: a wrong header, a short or long row, an unknown status, an id that is not 32
    letters a to p, an empty name, folder or finding, a name or id or folder given twice."""
    rows, header = [], None
    for number, line in enumerate(Path(path).read_text(encoding="utf-8").splitlines(), 1):
        if not line.strip():
            continue
        if line.startswith("#"):
            fields = line.lstrip("# ").split("\t")
            if len(fields) > 1:
                header = tuple(fields)
            continue
        if header != COLUMNS:
            raise ValueError(f"{path}:{number}: the header line must be '# {chr(9).join(COLUMNS)}' before the rows")
        fields = line.split("\t")
        if len(fields) != len(COLUMNS):
            raise ValueError(f"{path}:{number}: {len(fields)} fields, not {len(COLUMNS)}")
        row = dict(zip(COLUMNS, (field.strip() for field in fields)))
        if row["status"] not in STATUSES:
            raise ValueError(f"{path}:{number}: status {row['status']!r} is not one of {', '.join(STATUSES)}")
        if not COMPONENT_ID.fullmatch(row["id"]):
            raise ValueError(f"{path}:{number}: {row['id']!r} is not a component id (32 letters a to p)")
        for column in ("name", "folder", "finding"):
            if not row[column]:
                raise ValueError(f"{path}:{number}: no {column}")
        for column in ("name", "id", "folder"):
            if any(other[column] == row[column] for other in rows):
                raise ValueError(f"{path}:{number}: the {column} {row[column]!r} is given twice")
        rows.append(row)
    if not rows:
        raise ValueError(f"{path}: no component")
    return rows


def allowed(rows):
    """The names chrome://components may list."""
    return frozenset(row["name"] for row in rows if row["status"] == "allowed")


def refused(rows):
    """{name: {id, folder, finding}} of the components the engine must not register."""
    return {row["name"]: {"id": row["id"], "folder": row["folder"], "finding": row["finding"]}
            for row in rows if row["status"] == "refused"}


def by_name(rows, name):
    """One row by its name; KeyError when the file has none."""
    for row in rows:
        if row["name"] == name:
            return row
    raise KeyError(f"{name} is not in {PATH.name}")
