# SPDX-License-Identifier: EUPL-1.2
"""Validation shared by the Clarity catalogue checker and generator."""

FORBIDDEN_CHORDS = {
    "Cmd+Shift+3",
    "Cmd+Shift+4",
    "Cmd+Shift+5",
    "Alt+F4",
    "F10",
}


def validate_commands(commands: list[dict], strings: dict) -> list[str]:
    errors: list[str] = []
    seen_ids: set[str] = set()
    seen_macos: set[tuple[str, str]] = set()
    seen_desktop: set[tuple[str, str]] = set()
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

        scope = entry.get("scope", "app")
        if scope not in ("app", "memo", "board", "activity", "spaces"):
            errors.append(f"command {cid!r} has invalid scope {scope!r}")
            continue

        for field, seen_set in (("macos", seen_macos), ("desktop", seen_desktop)):
            chord = entry.get(field)
            if not isinstance(chord, str) or not chord:
                errors.append(f"command {cid!r} missing {field} chord")
                continue
            for binding in chord.split("|"):
                if not binding:
                    errors.append(f"empty {field} chord on command {cid!r}")
                    continue
                key = (scope, binding)
                if key in seen_set:
                    errors.append(f"duplicate {field} chord {binding!r} in {scope!r} on command {cid!r}")
                seen_set.add(key)
                if binding in FORBIDDEN_CHORDS or "Ctrl+Alt+" in binding:
                    errors.append(f"forbidden {field} chord {binding!r} on command {cid!r}")

    return errors
