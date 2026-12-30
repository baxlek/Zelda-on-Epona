#!/usr/bin/env python3
"""Package the Courage-Reborn Luau mod (courage-reborn/) into a .crm archive.

Courage-Reborn's mod loader (a Petrichor host) only accepts mods as a loose folder or as a
zip archive whose extension is .crm or .zip and which contains mod.json at its root (see
pc/src/mod/runtime.cpp's archiveFormats() and pc/src/mod/registry.cpp's resolveSource() in
the Courage-Reborn source). This writes a deterministic zip, named with a .crm extension,
containing courage-reborn/'s mod.json plus its *.luau sources. Markdown docs (e.g.
PORTING_NOTES.md) are left out of the installable package since the mod loader never reads
them.

Usage: package_crm.py [-o dist/zelda_on_epona.crm] [courage-reborn]
"""

import argparse
import json
import sys
import zipfile
from pathlib import Path


def fail(message: str) -> None:
    print(f"error: {message}", file=sys.stderr)
    sys.exit(1)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    default_source = Path(__file__).resolve().parent.parent / "courage-reborn"
    parser.add_argument("source", nargs="?", default=default_source, type=Path,
                         help="mod directory containing mod.json (default: courage-reborn/)")
    parser.add_argument("-o", "--output", type=Path,
                         help="output .crm path (default: dist/<mod id>.crm)")
    args = parser.parse_args()

    source = args.source
    manifest_path = source / "mod.json"
    if not manifest_path.is_file():
        fail(f"{manifest_path} not found")

    manifest = json.loads(manifest_path.read_text())
    mod_id = manifest.get("id")
    if not mod_id:
        fail(f"{manifest_path} has no 'id'")

    entry = manifest.get("entry")
    if entry and not (source / entry).is_file():
        fail(f"{manifest_path} declares entry '{entry}' but {source / entry} does not exist")

    output = args.output or (Path("dist") / f"{mod_id}.crm")
    output.parent.mkdir(parents=True, exist_ok=True)

    files = sorted(p for p in source.rglob("*") if p.is_file() and p.suffix.lower() != ".md")
    if manifest_path not in files:
        fail(f"{manifest_path} was unexpectedly excluded from the package")

    with zipfile.ZipFile(output, "w", zipfile.ZIP_DEFLATED) as out:
        for file in files:
            info = zipfile.ZipInfo(file.relative_to(source).as_posix(), date_time=(1980, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            out.writestr(info, file.read_bytes())

    print(f"wrote {output} ({len(files)} file(s)) for mod '{mod_id}'")


if __name__ == "__main__":
    main()
