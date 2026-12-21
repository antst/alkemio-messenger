#!/usr/bin/env bash
# Builds Rust alkemio-ffi Android shared libraries (arm64-v8a + x86_64),
# generates UniFFI Kotlin bindings, and syncs Clarity Kotlin design tokens & Lucide vector icons.
#
# Usage:
#   scripts/build-android-ffi.sh                 # debug build (default)
#   scripts/build-android-ffi.sh --release       # release build
#   scripts/build-android-ffi.sh --bindings-only # sync Kotlin bindings, tokens & icons without cargo-ndk

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ANDROID_DIR="$ROOT_DIR/clients/android"
GEN_KOTLIN_DIR="$ANDROID_DIR/app/src/generated/kotlin"
JNI_LIBS_DIR="$ANDROID_DIR/app/src/main/jniLibs"
DRAWABLE_DIR="$ANDROID_DIR/app/src/main/res/drawable"

RELEASE_FLAG=()
BUILD_PROFILE="debug"
BINDINGS_ONLY=0

for arg in "$@"; do
    case "$arg" in
        --release)
            RELEASE_FLAG=(--release)
            BUILD_PROFILE="release"
            ;;
        --bindings-only)
            BINDINGS_ONLY=1
            ;;
        -h|--help)
            sed -n '2,9p' "$0"
            exit 0
            ;;
        *)
            echo "Unknown option: $arg" >&2
            exit 2
            ;;
    esac
done

cd "$ROOT_DIR"

# 1. Generate Clarity design tokens (Kotlin) and sync into Android generated sources
echo "==> Generating Alkemio Clarity design assets..."
python3 "$ROOT_DIR/scripts/gen-design-assets.py" --write
mkdir -p "$GEN_KOTLIN_DIR/io/alkem/messenger/design"
cp "$ROOT_DIR/target/design-kotlin/AlkemioClarityTokens.kt" \
    "$GEN_KOTLIN_DIR/io/alkem/messenger/design/AlkemioClarityTokens.kt"

# 2. Convert bundled Lucide SVGs (design/icons.json) to Android Vector Drawables
echo "==> Syncing Lucide Android Vector Drawables..."
mkdir -p "$DRAWABLE_DIR"
python3 - "$ROOT_DIR" "$DRAWABLE_DIR" <<'PYEOF'
import json
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

root = Path(sys.argv[1])
out_dir = Path(sys.argv[2])
icons_doc = json.loads((root / "design" / "icons.json").read_text(encoding="utf-8"))
lucide_dir = root / "design" / "icons" / "lucide"

def fmt(v: float) -> str:
    s = f"{v:.3f}".rstrip("0").rstrip(".")
    return "0" if s in ("", "-0") else s

def elem_to_path_data(el: ET.Element) -> str | None:
    tag = el.tag.split("}")[-1]
    if tag == "path":
        return el.attrib.get("d")
    if tag == "line":
        x1, y1 = float(el.attrib["x1"]), float(el.attrib["y1"])
        x2, y2 = float(el.attrib["x2"]), float(el.attrib["y2"])
        return f"M{fmt(x1)},{fmt(y1)}L{fmt(x2)},{fmt(y2)}"
    if tag == "circle":
        cx, cy, r = float(el.attrib["cx"]), float(el.attrib["cy"]), float(el.attrib["r"])
        return (
            f"M{fmt(cx - r)},{fmt(cy)}"
            f"a{fmt(r)},{fmt(r)} 0 1,0 {fmt(2 * r)},0"
            f"a{fmt(r)},{fmt(r)} 0 1,0 {fmt(-2 * r)},0z"
        )
    if tag == "rect":
        x = float(el.attrib.get("x", "0"))
        y = float(el.attrib.get("y", "0"))
        w = float(el.attrib["width"])
        h = float(el.attrib["height"])
        rx = float(el.attrib.get("rx", el.attrib.get("ry", "0")))
        ry = float(el.attrib.get("ry", str(rx)))
        rx = min(rx, w / 2.0)
        ry = min(ry, h / 2.0)
        if rx <= 0.0 and ry <= 0.0:
            return f"M{fmt(x)},{fmt(y)}h{fmt(w)}v{fmt(h)}h{fmt(-w)}z"
        return (
            f"M{fmt(x + rx)},{fmt(y)}"
            f"h{fmt(w - 2 * rx)}"
            f"a{fmt(rx)},{fmt(ry)} 0 0,1 {fmt(rx)},{fmt(ry)}"
            f"v{fmt(h - 2 * ry)}"
            f"a{fmt(rx)},{fmt(ry)} 0 0,1 {fmt(-rx)},{fmt(ry)}"
            f"h{fmt(-(w - 2 * rx))}"
            f"a{fmt(rx)},{fmt(ry)} 0 0,1 {fmt(-rx)},{fmt(-ry)}"
            f"v{fmt(-(h - 2 * ry))}"
            f"a{fmt(rx)},{fmt(ry)} 0 0,1 {fmt(rx)},{fmt(-ry)}z"
        )
    return None

stems = sorted(set(icons_doc["icons"].values()))
for stem in stems:
    svg_path = lucide_dir / f"{stem}.svg"
    if not svg_path.exists():
        raise FileNotFoundError(f"Missing Lucide SVG: {svg_path}")
    svg_root = ET.parse(svg_path).getroot()
    paths = []
    for child in svg_root:
        d = elem_to_path_data(child)
        if d:
            paths.append(d)
    res_name = "ic_clarity_" + stem.replace("-", "_")
    lines = [
        '<!-- GENERATED FROM design/icons/lucide — DO NOT EDIT BY HAND -->',
        '<vector xmlns:android="http://schemas.android.com/apk/res/android"',
        '    android:width="24dp"',
        '    android:height="24dp"',
        '    android:viewportWidth="24"',
        '    android:viewportHeight="24">',
    ]
    for d in paths:
        lines.append('    <path')
        lines.append(f'        android:pathData="{d}"')
        lines.append('        android:fillColor="#00000000"')
        lines.append('        android:strokeWidth="2"')
        lines.append('        android:strokeColor="#FFFFFFFF"')
        lines.append('        android:strokeLineCap="round"')
        lines.append('        android:strokeLineJoin="round" />')
    lines.append("</vector>")
    lines.append("")
    (out_dir / f"{res_name}.xml").write_text("\n".join(lines), encoding="utf-8")

print(f"Synced {len(stems)} Lucide Android Vector Drawables.")
PYEOF

# 3. Generate UniFFI Kotlin bindings from host libalkemio_ffi
echo "==> Generating UniFFI Kotlin bindings..."
make bindings-kotlin
mkdir -p "$GEN_KOTLIN_DIR/uniffi/alkemio_ffi"
cp "$ROOT_DIR/target/uniffi-kotlin/uniffi/alkemio_ffi/alkemio_ffi.kt" \
    "$GEN_KOTLIN_DIR/uniffi/alkemio_ffi/alkemio_ffi.kt"

# Deterministic fail-loud patch for upstream UniFFI 0.33 Kotlin codegen bug:
# `FfiError` variants with field `message: String` emit both `val \`message\`: kotlin.String`
# and `override val message get() = ...` on `FfiException : kotlin.Exception()`.
# Fails loudly if upstream UniFFI changes this codegen so the workaround can be retired cleanly.
python3 - "$GEN_KOTLIN_DIR/uniffi/alkemio_ffi/alkemio_ffi.kt" <<'PYEOF'
import re
import sys
from pathlib import Path

path = Path(sys.argv[1])
src = path.read_text(encoding="utf-8")
pattern = re.compile(
    r"val `message`: kotlin\.String\n(\s*)\) : FfiException\(\) \{\n\s*override val message\n\s*get\(\) = \"message=\$\{ `message` \}\"\n\s*\}",
    re.MULTILINE,
)
patched, count = pattern.subn(r"override val `message`: kotlin.String\n\1) : FfiException()", src)
if count == 0:
    raise SystemExit(
        "ERROR: Expected UniFFI FfiException `message` conflict pattern not found in alkemio_ffi.kt. "
        "Upstream UniFFI may have fixed this — please inspect and update scripts/build-android-ffi.sh."
    )
path.write_text(patched, encoding="utf-8")
print(f"Applied deterministic UniFFI FfiException `message` override patch ({count} variants).")
PYEOF

# 4. Cross-compile native Android .so libraries via cargo-ndk
if [[ "$BINDINGS_ONLY" -eq 0 ]]; then
    if [[ -z "${ANDROID_NDK_HOME:-}" ]]; then
        if [[ -n "${ANDROID_HOME:-}" && -d "$ANDROID_HOME/ndk" ]]; then
            LATEST_NDK="$(ls -1 "$ANDROID_HOME/ndk" | sort -V | tail -n 1)"
            if [[ -n "$LATEST_NDK" ]]; then
                export ANDROID_NDK_HOME="$ANDROID_HOME/ndk/$LATEST_NDK"
            fi
        fi
    fi

    if [[ -z "${ANDROID_NDK_HOME:-}" || ! -d "$ANDROID_NDK_HOME" ]]; then
        echo "ERROR: ANDROID_NDK_HOME is not set or does not exist." >&2
        exit 1
    fi

    echo "==> Building Android jniLibs ($BUILD_PROFILE) with NDK: $ANDROID_NDK_HOME"
    mkdir -p "$JNI_LIBS_DIR"
    cargo ndk \
        -t arm64-v8a \
        -t x86_64 \
        -o "$JNI_LIBS_DIR" \
        build -p alkemio-ffi "${RELEASE_FLAG[@]}"

    echo "==> Built Android native libraries:"
    ls -lh "$JNI_LIBS_DIR/arm64-v8a/libalkemio_ffi.so" "$JNI_LIBS_DIR/x86_64/libalkemio_ffi.so"
else
    echo "==> Skipping cargo-ndk (--bindings-only)."
fi

echo "==> Android FFI & design sync complete."
