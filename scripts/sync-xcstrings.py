#!/usr/bin/env python3
"""Regenerate Localizable.xcstrings from the shipped .lproj/Localizable.strings.

The app ships the two `.lproj` folders (build.sh copies them into
Contents/Resources); the `.xcstrings` file is a source-tree mirror for Xcode and
is NOT compiled into the bundle. Keeping it in sync avoids a stale, corrupted
mirror drifting from the real strings. Run after editing any `.strings` file:

    python3 scripts/sync-xcstrings.py
"""
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RES = ROOT / "Sources/Cippenheimer/Resources"
LINE = re.compile(r'^\s*"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;\s*$')


def unescape(value: str) -> str:
    return value.replace('\\"', '"').replace("\\\\", "\\").replace("\\n", "\n")


def parse(path: Path) -> dict:
    result = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        match = LINE.match(line)
        if match:
            result[unescape(match.group(1))] = unescape(match.group(2))
    return result


def main() -> None:
    en = parse(RES / "en.lproj/Localizable.strings")
    de = parse(RES / "de.lproj/Localizable.strings")
    keys = sorted(set(en) | set(de))
    strings = {}
    for key in keys:
        localizations = {}
        if key in en:
            localizations["en"] = {"stringUnit": {"state": "translated", "value": en[key]}}
        if key in de:
            localizations["de"] = {"stringUnit": {"state": "translated", "value": de[key]}}
        strings[key] = {"extractionState": "manual", "localizations": localizations}
    document = {"sourceLanguage": "en", "strings": strings, "version": "1.0"}
    target = RES / "Localizable.xcstrings"
    target.write_text(json.dumps(document, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    missing_de = [k for k in en if k not in de]
    print(f"wrote {target.relative_to(ROOT)} with {len(keys)} keys")
    if missing_de:
        print(f"warning: {len(missing_de)} keys lack a German translation")


if __name__ == "__main__":
    main()