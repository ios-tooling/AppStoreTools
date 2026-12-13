"""Compare Apple's complete API and regenerate the selected Swift surface in isolation."""
import argparse
import collections
import csv
import difflib
import hashlib
import io
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile

from inventory import inventory

ROOT = Path(__file__).resolve().parents[1]
API = ROOT / "API"
INDEXES = ["Purchases.md", "Management.md"]
URL = "https://developer.apple.com/sample-code/app-store-connect/app-store-connect-openapi-specification.zip"


def digest(data):
    return hashlib.sha256(data).hexdigest()


def fingerprint(obj):
    return digest(json.dumps(obj, sort_keys=True, separators=(",", ":")).encode())


def csv_text(rows):
    buffer = io.StringIO()
    csv.writer(buffer, lineterminator="\n").writerows(rows)
    return buffer.getvalue()


def coverage(spec, raw):
    covered = {}
    for index in INDEXES:
        text = (ROOT / index).read_text()
        for method, path, name in re.findall(r"^\| (\w+) \| `([^`]+)` \| (\w+)", text, re.M):
            key = (method, path)
            if key in covered:
                raise ValueError(f"Duplicate mapping {key}")
            covered[key] = (index[:-3], name)
    rows = [["method", "path", "operationId", "tags", "surface", "deprecated", "otherMedia", "sha256"]]
    counts = collections.defaultdict(collections.Counter)
    totals = collections.Counter()
    for _, tags, method, path, name, deprecated, media in sorted(inventory(spec), key=lambda row: row[3:5]):
        surface, mapped = covered.pop((method, path), ("Unmapped", ""))
        if mapped and name != mapped:
            surface = "Renamed"
        entry = spec["paths"][path]
        signature = fingerprint([entry.get("parameters", []), entry[method.lower()]])
        rows.append([method, path, name, tags, surface, deprecated, media, signature])
        counts[tags][surface] += 1
        totals[surface] += 1
    schemas = [["schema", "sha256"]] + [[key, fingerprint(value)] for key, value in
                                        sorted(spec["components"]["schemas"].items())]
    version = spec["info"]["version"]
    baseline = {"version": version, "source": URL, "sha256": digest(raw), "operations": len(rows)-1,
                "schemas": len(schemas)-1, "counts": dict(totals)}
    summary = [f"# Apple OpenAPI {version} coverage", "",
               f"Of {len(rows)-1} operations, {totals['Purchases']} map to [purchases](../Purchases.md) and "
               f"{totals['Management']} to [management](../Management.md). "
               f"The other {totals['Unmapped']} have no generated operation.", "",
               "The [inventory](operations.csv) includes every method and path, including deprecated routes. "
               "Each operation is counted once. Counts describe generated bindings. Live permissions and account behavior vary.", "",
               "| Apple tags | Purchases | Management | Unmapped |", "|---|---:|---:|---:|"]
    for tag, values in sorted(counts.items()):
        title = tag.replace("|", ", ")
        summary.append(f"| {title} | {values['Purchases']} | {values['Management']} | {values['Unmapped']} |")
    files = {"baseline.json": json.dumps(baseline, indent=2, sort_keys=True) + "\n",
             "operations.csv": csv_text(rows), "schemas.csv": csv_text(schemas), "README.md": "\n".join(summary)+"\n"}
    return files, covered, totals["Renamed"]


def verify_generation(raw):
    with tempfile.TemporaryDirectory() as folder:
        base = Path(folder)
        for directory in ["Scripts", "Sources/AppStoreTools", "Tests/AppStoreToolsTests"]:
            (base / directory).mkdir(parents=True)
        generator = base / "Scripts/purchases.py"
        shutil.copyfile(ROOT / "Scripts/purchases.py", generator)
        source = base / "openapi.oas.json"
        source.write_bytes(raw)
        subprocess.run([sys.executable, str(generator), str(source)], check=True)
        for path in sorted(base.rglob("*")):
            if not path.is_file() or path in [generator, source]:
                continue
            relative = path.relative_to(base)
            if path.read_bytes() != (ROOT / relative).read_bytes():
                raise ValueError(f"Regeneration changed {relative}. Review Scripts/purchases.py and regenerate.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("spec", type=Path, help="Apple ZIP or extracted openapi.oas.json")
    parser.add_argument("--update", action="store_true", help="Refresh inventory after reviewing and regenerating bindings")
    args = parser.parse_args()
    if zipfile.is_zipfile(args.spec):
        with zipfile.ZipFile(args.spec) as archive:
            raw = archive.read("openapi.oas.json")
    else:
        raw = args.spec.read_bytes()
    files, removed, renamed = coverage(json.loads(raw), raw)
    print(files["baseline.json"])
    changed = False
    for name, value in files.items():
        path = API / name
        old = path.read_text() if path.is_file() else ""
        if old != value:
            changed = True
            if not args.update:
                diff = difflib.unified_diff(old.splitlines(), value.splitlines(), name, "Apple/" + name, n=0)
                for line in diff:
                    print(line.rstrip())
    if removed:
        print("Missing indexed routes:", sorted(removed))
    if removed or renamed or (changed and not args.update):
        sys.exit("OpenAPI drift detected. Review the diff before updating the baseline.")
    verify_generation(raw)
    if args.update:
        API.mkdir(exist_ok=True)
        for name, value in files.items():
            (API / name).write_text(value)
    print("All selected routes and generated files verified.")


if __name__ == "__main__":
    main()
