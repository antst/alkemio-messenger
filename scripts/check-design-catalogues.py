#!/usr/bin/env python3
"""Validates shared cross-platform design catalogues (`design/strings.json`, `design/commands.json`)."""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
STRINGS_PATH = ROOT / "design" / "strings.json"
COMMANDS_PATH = ROOT / "design" / "commands.json"

BANNED_JARGON_PATTERNS = [
    re.compile(r"\bDM\b"),
    re.compile(r"\bDMs\b"),
    re.compile(r"direct\s+message", re.IGNORECASE),
    re.compile(r"room\s+info", re.IGNORECASE),
    re.compile(r"homeserver", re.IGNORECASE),
    re.compile(r"\bmatrix\b", re.IGNORECASE),
    re.compile(r"\boauth\b", re.IGNORECASE),
    re.compile(r"sliding\s+sync", re.IGNORECASE),
    re.compile(r"FfiError"),
]

FORBIDDEN_CHORDS = {
    "Cmd+Shift+3",
    "Cmd+Shift+4",
    "Cmd+Shift+5",
    "Alt+F4",
    "F10",
}


def main() -> int:
    strings_doc = json.loads(STRINGS_PATH.read_text(encoding="utf-8"))
    commands_doc = json.loads(COMMANDS_PATH.read_text(encoding="utf-8"))

    strings = strings_doc.get("strings")
    if not isinstance(strings, dict) or not strings:
        print("ERROR: design/strings.json must define a non-empty 'strings' map", file=sys.stderr)
        return 1

    errors: list[str] = []
    for key, value in strings.items():
        if not isinstance(value, str) or not value.strip():
            errors.append(f"strings[{key!r}] must be a non-empty string")
            continue
        for pat in BANNED_JARGON_PATTERNS:
            if pat.search(value):
                errors.append(f"strings[{key!r}] contains banned jargon ({pat.pattern}): {value!r}")

    commands = commands_doc.get("commands")
    if not isinstance(commands, list) or not commands:
        errors.append("design/commands.json must define a non-empty 'commands' array")
        commands = []

    seen_ids: set[str] = set()
    seen_macos: set[str] = set()
    seen_desktop: set[str] = set()
    for entry in commands:
        cid = entry.get("id")
        if not isinstance(cid, str) or not cid:
            errors.append(f"command entry missing id: {entry!r}")
            continue
        if cid in seen_ids:
            errors.append(f"duplicate command id: {cid!r}")
        seen_ids.add(cid)

        label_key = entry.get("label_key")
        if label_key not in strings:
            errors.append(f"command {cid!r} references missing label_key {label_key!r}")

        for field, seen_set in (("macos", seen_macos), ("desktop", seen_desktop)):
            chord = entry.get(field)
            if not isinstance(chord, str) or not chord:
                errors.append(f"command {cid!r} missing {field} chord")
                continue
            if chord in seen_set:
                errors.append(f"duplicate {field} chord {chord!r} on command {cid!r}")
            seen_set.add(chord)
            if chord in FORBIDDEN_CHORDS or "Ctrl+Alt+" in chord:
                errors.append(f"forbidden {field} chord {chord!r} on command {cid!r}")

    if errors:
        for err in errors:
            print(f"ERROR: {err}", file=sys.stderr)
        return 1

    print(
        f"design catalogues OK: {len(strings)} strings (0 jargon hits), "
        f"{len(commands)} commands verified."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
