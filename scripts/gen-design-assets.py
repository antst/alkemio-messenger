#!/usr/bin/env python3
"""Generates cross-platform Clarity design assets from `design/*.json` and `design/icons/lucide/*.svg`.

Targets:
  - Swift:  clients/apple/AlkemioAppleKit/Sources/AlkemioAppleKit/Generated/
              AlkemioClarityTokens.swift
              AlkemioStrings.swift
              AlkemioCommands.swift
              AlkemioIcons.swift
  - Qt QML: design/generated/qml/
              ClarityTokens.qml
              ClarityStrings.qml
              ClarityCommands.qml
              ClarityIcons.qml
  - Kotlin: target/design-kotlin/
              AlkemioClarityTokens.kt

Usage:
  python3 scripts/gen-design-assets.py --write
  python3 scripts/gen-design-assets.py --check
"""

from __future__ import annotations

import argparse
import json
import math
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

sys.dont_write_bytecode = True
from design_commands import validate_commands

ROOT = Path(__file__).resolve().parent.parent
DESIGN_DIR = ROOT / "design"
TOKENS_PATH = DESIGN_DIR / "tokens.json"
STRINGS_PATH = DESIGN_DIR / "strings.json"
COMMANDS_PATH = DESIGN_DIR / "commands.json"
ICONS_MANIFEST_PATH = DESIGN_DIR / "icons.json"
LUCIDE_DIR = DESIGN_DIR / "icons" / "lucide"

SWIFT_OUT_DIR = (
    ROOT / "clients" / "apple" / "AlkemioAppleKit" / "Sources" / "AlkemioAppleKit" / "Generated"
)
QML_OUT_DIR = DESIGN_DIR / "generated" / "qml"
KOTLIN_OUT_DIR = ROOT / "target" / "design-kotlin"

HEX_RE = re.compile(r"^#([0-9A-Fa-f]{6})$")
RGBA_RE = re.compile(
    r"^rgba\(\s*(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*([0-9]*\.?[0-9]+)\s*\)$"
)
QML_SIGNAL_NAME_RE = re.compile(r"^on[A-Z]")

GENERATED_HEADER = (
    "// GENERATED FILE — DO NOT EDIT BY HAND.\n"
    "// Source: design/tokens.json, design/strings.json, design/commands.json, design/icons.json\n"
    "// Regenerate with: python3 scripts/gen-design-assets.py --write\n"
)


def parse_color(raw: str) -> tuple[float, float, float, float]:
    """Parses #RRGGBB or rgba(r, g, b, a) into normalized (r, g, b, a) in 0..1."""
    m = HEX_RE.match(raw.strip())
    if m:
        hx = m.group(1)
        return (
            int(hx[0:2], 16) / 255.0,
            int(hx[2:4], 16) / 255.0,
            int(hx[4:6], 16) / 255.0,
            1.0,
        )
    m = RGBA_RE.match(raw.strip())
    if m:
        r, g, b = int(m.group(1)), int(m.group(2)), int(m.group(3))
        a = float(m.group(4))
        if not (0 <= r <= 255 and 0 <= g <= 255 and 0 <= b <= 255 and 0.0 <= a <= 1.0):
            raise ValueError(f"Out-of-range rgba color: {raw!r}")
        return (r / 255.0, g / 255.0, b / 255.0, a)
    raise ValueError(f"Unsupported color format: {raw!r}")


def color_to_argb_hex(raw: str) -> str:
    r, g, b, a = parse_color(raw)
    ai = round(a * 255)
    ri = round(r * 255)
    gi = round(g * 255)
    bi = round(b * 255)
    return f"0x{ai:02X}{ri:02X}{gi:02X}{bi:02X}"


def color_to_qml(raw: str) -> str:
    r, g, b, a = parse_color(raw)
    if abs(a - 1.0) < 1e-6:
        return f'"#{round(r * 255):02X}{round(g * 255):02X}{round(b * 255):02X}"'
    return f"Qt.rgba({r:.4f}, {g:.4f}, {b:.4f}, {a:.4f})"


def camel_ident(key: str) -> str:
    parts = re.split(r"[^a-zA-Z0-9]+", key)
    parts = [p for p in parts if p]
    if not parts:
        raise ValueError(f"Empty identifier from key {key!r}")
    out = parts[0][0].lower() + parts[0][1:] + "".join(p[0].upper() + p[1:] for p in parts[1:])
    if out[0].isdigit():
        out = "n" + out
    return out


def escape_swift_string(val: str) -> str:
    return (
        val.replace("\\", "\\\\")
        .replace('"', '\\"')
        .replace("\n", "\\n")
        .replace("\r", "\\r")
        .replace("\t", "\\t")
    )


def escape_qml_string(val: str) -> str:
    return escape_swift_string(val)


def escape_kotlin_string(val: str) -> str:
    return escape_swift_string(val).replace("$", "\\$")


# ---- SVG Path -> Cubic Bezier Converter (W3C SVG F.6.5) ----

SVG_TOKEN_RE = re.compile(r"[A-Za-z]|[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?")


def arc_to_cubics(
    x1: float,
    y1: float,
    rx: float,
    ry: float,
    phi_deg: float,
    large_arc: int,
    sweep: int,
    x2: float,
    y2: float,
) -> list[tuple[float, float, float, float, float, float]]:
    if abs(x1 - x2) < 1e-9 and abs(y1 - y2) < 1e-9:
        return []
    rx = abs(rx)
    ry = abs(ry)
    if rx < 1e-9 or ry < 1e-9:
        return [(x1, y1, x2, y2, x2, y2)]

    phi = math.radians(phi_deg % 360.0)
    cos_p = math.cos(phi)
    sin_p = math.sin(phi)

    dx2 = (x1 - x2) / 2.0
    dy2 = (y1 - y2) / 2.0
    x1p = cos_p * dx2 + sin_p * dy2
    y1p = -sin_p * dx2 + cos_p * dy2

    lam = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
    if lam > 1.0:
        s = math.sqrt(lam)
        rx *= s
        ry *= s

    rx2, ry2 = rx * rx, ry * ry
    x1p2, y1p2 = x1p * x1p, y1p * y1p
    num = max(0.0, rx2 * ry2 - rx2 * y1p2 - ry2 * x1p2)
    den = rx2 * y1p2 + ry2 * x1p2
    factor = math.sqrt(num / den) if den > 1e-12 else 0.0
    if large_arc == sweep:
        factor = -factor

    cxp = factor * (rx * y1p / ry)
    cyp = factor * (-ry * x1p / rx)
    cx = cos_p * cxp - sin_p * cyp + (x1 + x2) / 2.0
    cy = sin_p * cxp + cos_p * cyp + (y1 + y2) / 2.0

    def vec_angle(ux: float, uy: float, vx: float, vy: float) -> float:
        dot = ux * vx + uy * vy
        mag = math.hypot(ux, uy) * math.hypot(vx, vy)
        cos_a = max(-1.0, min(1.0, dot / mag)) if mag > 1e-12 else 1.0
        ang = math.acos(cos_a)
        if ux * vy - uy * vx < 0:
            ang = -ang
        return ang

    ux, uy = (x1p - cxp) / rx, (y1p - cyp) / ry
    vx, vy = (-x1p - cxp) / rx, (-y1p - cyp) / ry
    theta1 = vec_angle(1.0, 0.0, ux, uy)
    dtheta = vec_angle(ux, uy, vx, vy)
    if not sweep and dtheta > 0:
        dtheta -= 2.0 * math.pi
    elif sweep and dtheta < 0:
        dtheta += 2.0 * math.pi

    segs = max(1, int(math.ceil(abs(dtheta) / (math.pi / 2.0))))
    delta = dtheta / segs
    t = (4.0 / 3.0) * math.tan(delta / 4.0)

    def pt(th: float) -> tuple[float, float]:
        ct, st = math.cos(th), math.sin(th)
        return (
            cx + cos_p * rx * ct - sin_p * ry * st,
            cy + sin_p * rx * ct + cos_p * ry * st,
        )

    def deriv(th: float) -> tuple[float, float]:
        ct, st = math.cos(th), math.sin(th)
        return (
            -cos_p * rx * st - sin_p * ry * ct,
            -sin_p * rx * st + cos_p * ry * ct,
        )

    out: list[tuple[float, float, float, float, float, float]] = []
    th = theta1
    for _ in range(segs):
        th2 = th + delta
        p1x, p1y = pt(th)
        p2x, p2y = pt(th2)
        d1x, d1y = deriv(th)
        d2x, d2y = deriv(th2)
        c1x, c1y = p1x + t * d1x, p1y + t * d1y
        c2x, c2y = p2x - t * d2x, p2y - t * d2y
        out.append((c1x, c1y, c2x, c2y, p2x, p2y))
        th = th2
    return out


def parse_svg_path_to_swift(d: str) -> list[str]:
    tokens = SVG_TOKEN_RE.findall(d)
    i = 0
    cmd = ""
    cx = cy = 0.0
    sx = sy = 0.0
    ops: list[str] = []

    def next_f() -> float:
        nonlocal i
        val = float(tokens[i])
        i += 1
        return val

    while i < len(tokens):
        if tokens[i].isalpha():
            cmd = tokens[i]
            i += 1
        elif cmd == "M":
            cmd = "L"
        elif cmd == "m":
            cmd = "l"

        if cmd in ("M", "m"):
            x, y = next_f(), next_f()
            if cmd == "m":
                x += cx
                y += cy
            cx, cy = x, y
            sx, sy = x, y
            ops.append(f"p.move(to: pt({cx:.3f}, {cy:.3f}))")
        elif cmd in ("L", "l"):
            x, y = next_f(), next_f()
            if cmd == "l":
                x += cx
                y += cy
            cx, cy = x, y
            ops.append(f"p.addLine(to: pt({cx:.3f}, {cy:.3f}))")
        elif cmd in ("H", "h"):
            x = next_f()
            if cmd == "h":
                x += cx
            cx = x
            ops.append(f"p.addLine(to: pt({cx:.3f}, {cy:.3f}))")
        elif cmd in ("V", "v"):
            y = next_f()
            if cmd == "v":
                y += cy
            cy = y
            ops.append(f"p.addLine(to: pt({cx:.3f}, {cy:.3f}))")
        elif cmd in ("C", "c"):
            x1, y1, x2, y2, x, y = (
                next_f(),
                next_f(),
                next_f(),
                next_f(),
                next_f(),
                next_f(),
            )
            if cmd == "c":
                x1 += cx
                y1 += cy
                x2 += cx
                y2 += cy
                x += cx
                y += cy
            cx, cy = x, y
            ops.append(
                f"p.addCurve(to: pt({x:.3f}, {y:.3f}), "
                f"control1: pt({x1:.3f}, {y1:.3f}), control2: pt({x2:.3f}, {y2:.3f}))"
            )
        elif cmd in ("A", "a"):
            rx, ry, rot = next_f(), next_f(), next_f()
            la, sw = int(round(next_f())), int(round(next_f()))
            x, y = next_f(), next_f()
            if cmd == "a":
                x += cx
                y += cy
            for c1x, c1y, c2x, c2y, ex, ey in arc_to_cubics(cx, cy, rx, ry, rot, la, sw, x, y):
                ops.append(
                    f"p.addCurve(to: pt({ex:.3f}, {ey:.3f}), "
                    f"control1: pt({c1x:.3f}, {c1y:.3f}), control2: pt({c2x:.3f}, {c2y:.3f}))"
                )
            cx, cy = x, y
        elif cmd in ("Z", "z"):
            ops.append("p.closeSubpath()")
            cx, cy = sx, sy
        else:
            raise ValueError(f"Unsupported SVG path command {cmd!r} in {d!r}")
    return ops


def parse_svg_file_to_swift(svg_path: Path) -> list[str]:
    root = ET.fromstring(svg_path.read_text(encoding="utf-8"))
    ops: list[str] = []
    for el in root:
        tag = el.tag.split("}")[-1]
        if tag == "path":
            ops.extend(parse_svg_path_to_swift(el.attrib["d"]))
        elif tag == "circle":
            cx = float(el.attrib["cx"])
            cy = float(el.attrib["cy"])
            r = float(el.attrib["r"])
            ops.append(
                f"p.addEllipse(in: CGRect(x: {(cx - r):.3f} * s, y: {(cy - r):.3f} * s, "
                f"width: {(2 * r):.3f} * s, height: {(2 * r):.3f} * s))"
            )
        elif tag == "rect":
            x = float(el.attrib.get("x", "0"))
            y = float(el.attrib.get("y", "0"))
            w = float(el.attrib["width"])
            h = float(el.attrib["height"])
            rx = float(el.attrib.get("rx", "0"))
            if rx > 0:
                ops.append(
                    f"p.addRoundedRect(in: CGRect(x: {x:.3f} * s, y: {y:.3f} * s, "
                    f"width: {w:.3f} * s, height: {h:.3f} * s), "
                    f"cornerSize: CGSize(width: {rx:.3f} * s, height: {rx:.3f} * s))"
                )
            else:
                ops.append(
                    f"p.addRect(CGRect(x: {x:.3f} * s, y: {y:.3f} * s, "
                    f"width: {w:.3f} * s, height: {h:.3f} * s))"
                )
        elif tag == "line":
            x1 = float(el.attrib["x1"])
            y1 = float(el.attrib["y1"])
            x2 = float(el.attrib["x2"])
            y2 = float(el.attrib["y2"])
            ops.append(f"p.move(to: pt({x1:.3f}, {y1:.3f}))")
            ops.append(f"p.addLine(to: pt({x2:.3f}, {y2:.3f}))")
        else:
            raise ValueError(f"Unsupported SVG element <{tag}> in {svg_path}")
    return ops


# ---- Validation ----


def validate_inputs(tokens: dict, strings: dict, commands: dict, icons_doc: dict) -> None:
    errors = validate_commands(commands["commands"], strings["strings"])
    if errors:
        raise ValueError("\n".join(errors))
    colors = tokens["colors"]
    variants = ("light", "dark", "highContrastLight", "highContrastDark")
    for v in variants:
        if v not in colors:
            raise ValueError(f"design/tokens.json missing colors.{v}")
    base_keys = set(colors["light"].keys())
    for k in base_keys:
        if QML_SIGNAL_NAME_RE.match(k):
            raise ValueError(
                f"Color token {k!r} starts with 'on<Uppercase>' which collides with QML signal handlers; rename it."
            )
    for v in variants:
        v_keys = set(colors[v].keys())
        if v_keys != base_keys:
            raise ValueError(f"colors.{v} keys mismatch colors.light: diff={v_keys ^ base_keys}")
        for k, raw in colors[v].items():
            parse_color(raw)

    palette = tokens["avatarPalette"]
    if len(palette) != 8:
        raise ValueError(f"avatarPalette must have exactly 8 colors (got {len(palette)})")
    for raw in palette:
        parse_color(raw)

    for scale in ("desktop", "mobile"):
        for k, spec in tokens["typography"][scale].items():
            if spec["weight"] not in ("regular", "medium", "semibold", "bold"):
                raise ValueError(f"Invalid font weight for typography.{scale}.{k}: {spec['weight']}")

    icons = icons_doc["icons"]
    for sem, stem in icons.items():
        svg_path = LUCIDE_DIR / f"{stem}.svg"
        if not svg_path.exists():
            raise ValueError(f"design/icons.json maps {sem!r} -> missing {svg_path}")
        parse_svg_file_to_swift(svg_path)


# ---- Swift Generators ----


def swift_rgba_tuple(raw: str) -> str:
    r, g, b, a = parse_color(raw)
    return f"({r:.4f}, {g:.4f}, {b:.4f}, {a:.4f})"


def swift_font_weight(weight: str) -> str:
    return {
        "regular": ".regular",
        "medium": ".medium",
        "semibold": ".semibold",
        "bold": ".bold",
    }[weight]


def generate_swift_tokens(tokens: dict) -> str:
    colors = tokens["colors"]
    lines: list[str] = [
        GENERATED_HEADER,
        "import SwiftUI",
        "#if os(macOS)",
        "import AppKit",
        "#else",
        "import UIKit",
        "#endif",
        "",
        "/// Platform-agnostic Alkemio Clarity design tokens generated from `design/tokens.json`.",
        "public enum ClarityTokens {",
        "    private typealias RGBA = (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat)",
        "",
        "    private static func adaptiveColor(",
        "        light: RGBA,",
        "        dark: RGBA,",
        "        highContrastLight: RGBA,",
        "        highContrastDark: RGBA",
        "    ) -> Color {",
        "        #if os(macOS)",
        "        let nsColor = NSColor(name: nil) { appearance in",
        "            let best = appearance.bestMatch(from: [",
        "                .aqua,",
        "                .darkAqua,",
        "                .accessibilityHighContrastAqua,",
        "                .accessibilityHighContrastDarkAqua,",
        "            ])",
        "            let c: RGBA",
        "            switch best {",
        "            case .accessibilityHighContrastDarkAqua:",
        "                c = highContrastDark",
        "            case .accessibilityHighContrastAqua:",
        "                c = highContrastLight",
        "            case .darkAqua:",
        "                c = dark",
        "            default:",
        "                c = light",
        "            }",
        "            return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)",
        "        }",
        "        return Color(nsColor: nsColor)",
        "        #else",
        "        let uiColor = UIColor { traits in",
        "            let isDark = traits.userInterfaceStyle == .dark",
        "            let isHighContrast = traits.accessibilityContrast == .high",
        "            let c: RGBA",
        "            if isDark {",
        "                c = isHighContrast ? highContrastDark : dark",
        "            } else {",
        "                c = isHighContrast ? highContrastLight : light",
        "            }",
        "            return UIColor(red: c.r, green: c.g, blue: c.b, alpha: c.a)",
        "        }",
        "        return Color(uiColor: uiColor)",
        "        #endif",
        "    }",
        "",
        "    public enum Colors {",
    ]
    for key in colors["light"]:
        lines.append(f"        public static let {key}: Color = ClarityTokens.adaptiveColor(")
        lines.append(f"            light: {swift_rgba_tuple(colors['light'][key])},")
        lines.append(f"            dark: {swift_rgba_tuple(colors['dark'][key])},")
        lines.append(f"            highContrastLight: {swift_rgba_tuple(colors['highContrastLight'][key])},")
        lines.append(f"            highContrastDark: {swift_rgba_tuple(colors['highContrastDark'][key])}")
        lines.append("        )")
    lines.append("    }")
    lines.append("")

    # Avatar palette
    lines.append("    public static let avatarPalette: [Color] = [")
    for raw in tokens["avatarPalette"]:
        r, g, b, a = parse_color(raw)
        lines.append(f"        Color(.sRGB, red: {r:.4f}, green: {g:.4f}, blue: {b:.4f}, opacity: {a:.4f}),")
    lines.append("    ]")
    lines.append("")

    # Typography
    lines.append("    public struct TypeToken: Sendable {")
    lines.append("        public let size: CGFloat")
    lines.append("        public let lineHeight: CGFloat")
    lines.append("        public let weight: Font.Weight")
    lines.append("        public let monospaced: Bool")
    lines.append("        public let monospacedDigits: Bool")
    lines.append("")
    lines.append("        public var font: Font {")
    lines.append("            let base: Font = monospaced")
    lines.append("                ? .system(size: size, weight: weight, design: .monospaced)")
    lines.append("                : .system(size: size, weight: weight)")
    lines.append("            return monospacedDigits ? base.monospacedDigit() : base")
    lines.append("        }")
    lines.append("    }")
    lines.append("")
    lines.append("    public enum Typography {")
    for key, d_spec in tokens["typography"]["desktop"].items():
        m_spec = tokens["typography"]["mobile"][key]
        lines.append("        #if os(macOS)")
        lines.append(
            f"        public static let {key} = TypeToken(size: {d_spec['size']}, lineHeight: {d_spec['lineHeight']}, "
            f"weight: {swift_font_weight(d_spec['weight'])}, monospaced: {'true' if d_spec['monospaced'] else 'false'}, "
            f"monospacedDigits: {'true' if d_spec['monospacedDigits'] else 'false'})"
        )
        lines.append("        #else")
        lines.append(
            f"        public static let {key} = TypeToken(size: {m_spec['size']}, lineHeight: {m_spec['lineHeight']}, "
            f"weight: {swift_font_weight(m_spec['weight'])}, monospaced: {'true' if m_spec['monospaced'] else 'false'}, "
            f"monospacedDigits: {'true' if m_spec['monospacedDigits'] else 'false'})"
        )
        lines.append("        #endif")
    lines.append("    }")
    lines.append("")

    # Spacing, Radii, Avatars, Layout
    for enum_name, section in (
        ("Space", "spacing"),
        ("Radius", "radii"),
        ("Avatar", "avatars"),
        ("Layout", "layout"),
    ):
        lines.append(f"    public enum {enum_name} {{")
        for k, v in tokens[section].items():
            lines.append(f"        public static let {k}: CGFloat = {v}")
        lines.append("    }")
        lines.append("")

    # Elevation
    lines.append("    public struct ShadowToken: Sendable {")
    lines.append("        public let color: Color")
    lines.append("        public let radius: CGFloat")
    lines.append("        public let x: CGFloat")
    lines.append("        public let y: CGFloat")
    lines.append("    }")
    lines.append("")
    lines.append("    public enum Elevation {")
    for k, spec in tokens["elevation"].items():
        r, g, b, a = parse_color(spec["color"])
        lines.append(
            f"        public static let {k} = ShadowToken("
            f"color: Color(.sRGB, red: {r:.4f}, green: {g:.4f}, blue: {b:.4f}, opacity: {a:.4f}), "
            f"radius: {spec['blur']}, x: {spec['x']}, y: {spec['y']})"
        )
    lines.append("    }")
    lines.append("")

    # Motion
    m = tokens["motion"]
    lines.append("    public enum Motion {")
    lines.append(f"        public static let fastSeconds: Double = {m['fastMs'] / 1000.0:.3f}")
    lines.append(f"        public static let standardSeconds: Double = {m['standardMs'] / 1000.0:.3f}")
    lines.append(f"        public static let springResponse: Double = {m['springResponse']}")
    lines.append(f"        public static let springDamping: Double = {m['springDamping']}")
    lines.append(f"        public static let hoverToolbarShowMs: Int = {m['hoverToolbarShowMs']}")
    lines.append(f"        public static let hoverToolbarExitGraceMs: Int = {m['hoverToolbarExitGraceMs']}")
    lines.append(f"        public static let reactionTooltipDelayMs: Int = {m['reactionTooltipDelayMs']}")
    lines.append(f"        public static let lightboxHudAutoHideMs: Int = {m['lightboxHudAutoHideMs']}")
    lines.append(f"        public static let cursorLerpMs: Int = {m['cursorLerpMs']}")
    lines.append(f"        public static let cameraFlyMs: Int = {m['cameraFlyMs']}")
    lines.append(f"        public static let reactionLifetimeMs: Int = {m['reactionLifetimeMs']}")
    lines.append(f"        public static let caretLabelHoldMs: Int = {m['caretLabelHoldMs']}")
    lines.append("        public static let fast: Animation = .easeOut(duration: fastSeconds)")
    lines.append("        public static let standard: Animation = .easeInOut(duration: standardSeconds)")
    lines.append("        public static let spring: Animation = .spring(response: springResponse, dampingFraction: springDamping)")
    lines.append("    }")
    lines.append("}")
    lines.append("")
    return "\n".join(lines)


def generate_swift_strings(strings_doc: dict) -> str:
    strings = strings_doc["strings"]
    lines = [
        GENERATED_HEADER,
        "import Foundation",
        "",
        "/// Shared human-first Clarity copy generated from `design/strings.json`.",
        "public enum ClarityStrings {",
    ]
    for k, v in strings.items():
        lines.append(f'    public static let {camel_ident(k)} = "{escape_swift_string(v)}"')
    lines.append("")
    lines.append("    public static let allByKey: [String: String] = [")
    for k, v in strings.items():
        lines.append(f'        "{escape_swift_string(k)}": "{escape_swift_string(v)}",')
    lines.append("    ]")
    lines.append("")
    lines.append("    public static func format(_ template: String, _ values: [String: String]) -> String {")
    lines.append("        var out = template")
    lines.append("        for (key, value) in values {")
    lines.append('            out = out.replacingOccurrences(of: "{\\(key)}", with: value)')
    lines.append("        }")
    lines.append("        return out")
    lines.append("    }")
    lines.append("}")
    lines.append("")
    return "\n".join(lines)


def scope_enabled(commands: list[dict]) -> bool:
    # Preserve the generated API for catalogues consisting entirely of app commands.
    return any(command.get("scope", "app") != "app" for command in commands)


def generate_swift_commands(commands_doc: dict) -> str:
    commands = commands_doc["commands"]
    scoped = scope_enabled(commands)
    lines = [
        GENERATED_HEADER,
        "import Foundation",
        "",
        "/// Cross-platform keyboard command table generated from `design/commands.json`.",
        "public struct ClarityCommand: Identifiable, Hashable, Sendable {",
        "    public let id: String",
        "    public let labelKey: String",
        "    public let category: String",
        "    public let macosChord: String",
        "    public let desktopChord: String",
        *(["    public let scope: String"] if scoped else []),
        "}",
        "",
        "public enum ClarityCommands {",
    ]
    for c in commands:
        ident = camel_ident(c["id"])
        scope = f', scope: "{c.get("scope", "app")}"' if scoped else ""
        lines.append(
            f'    public static let {ident} = ClarityCommand('
            f'id: "{escape_swift_string(c["id"])}", '
            f'labelKey: "{escape_swift_string(c["label_key"])}", '
            f'category: "{escape_swift_string(c["category"])}", '
            f'macosChord: "{escape_swift_string(c["macos"])}", '
            f'desktopChord: "{escape_swift_string(c["desktop"])}"{scope})'
        )
    lines.append("")
    lines.append("    public static let all: [ClarityCommand] = [")
    for c in commands:
        lines.append(f"        {camel_ident(c['id'])},")
    lines.append("    ]")
    lines.append("}")
    lines.append("")
    return "\n".join(lines)


def generate_swift_icons(icons_doc: dict) -> str:
    icons: dict[str, str] = icons_doc["icons"]
    unique_stems = sorted(set(icons.values()))
    lines = [
        GENERATED_HEADER,
        "import SwiftUI",
        "",
        "/// Bundled Lucide vector icon set generated from `design/icons.json` and `design/icons/lucide/*.svg`.",
        "public enum ClarityIcon: String, CaseIterable, Hashable, Sendable {",
    ]
    for sem, stem in icons.items():
        lines.append(f'    case {camel_ident(sem)} = "{escape_swift_string(sem)}"')
    lines.append("")
    lines.append("    public var lucideName: String {")
    lines.append("        switch self {")
    for sem, stem in icons.items():
        lines.append(f'        case .{camel_ident(sem)}: return "{escape_swift_string(stem)}"')
    lines.append("        }")
    lines.append("    }")
    lines.append("}")
    lines.append("")
    lines.append("public struct ClarityIconShape: Shape {")
    lines.append("    public let icon: ClarityIcon")
    lines.append("")
    lines.append("    public init(_ icon: ClarityIcon) {")
    lines.append("        self.icon = icon")
    lines.append("    }")
    lines.append("")
    lines.append("    public func path(in rect: CGRect) -> Path {")
    lines.append("        let s = min(rect.width, rect.height) / 24.0")
    lines.append("        let ox = rect.minX + (rect.width - 24.0 * s) / 2.0")
    lines.append("        let oy = rect.minY + (rect.height - 24.0 * s) / 2.0")
    lines.append("        @inline(__always) func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {")
    lines.append("            CGPoint(x: ox + x * s, y: oy + y * s)")
    lines.append("        }")
    lines.append("        var p = Path()")
    lines.append("        switch icon.lucideName {")
    for stem in unique_stems:
        ops = parse_svg_file_to_swift(LUCIDE_DIR / f"{stem}.svg")
        lines.append(f'        case "{escape_swift_string(stem)}":')
        for op in ops:
            # Adjust CGRect origin by (ox, oy) for addEllipse / addRoundedRect / addRect
            op_adj = op.replace("CGRect(x: ", "CGRect(x: ox + ").replace(", y: ", ", y: oy + ")
            lines.append(f"            {op_adj}")
    lines.append("        default:")
    lines.append("            break")
    lines.append("        }")
    lines.append("        return p")
    lines.append("    }")
    lines.append("}")
    lines.append("")
    lines.append("public struct ClarityIconView: View {")
    lines.append("    public let icon: ClarityIcon")
    lines.append("    public let size: CGFloat")
    lines.append("    public let lineWidth: CGFloat")
    lines.append("")
    lines.append("    public init(_ icon: ClarityIcon, size: CGFloat = 15, lineWidth: CGFloat = 1.75) {")
    lines.append("        self.icon = icon")
    lines.append("        self.size = size")
    lines.append("        self.lineWidth = lineWidth")
    lines.append("    }")
    lines.append("")
    lines.append("    public var body: some View {")
    lines.append("        ClarityIconShape(icon)")
    lines.append("            .stroke(style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))")
    lines.append("            .frame(width: size, height: size)")
    lines.append("    }")
    lines.append("}")
    lines.append("")
    return "\n".join(lines)


# ---- Qt 6 / QML Generators ----


def generate_qml_tokens(tokens: dict) -> str:
    colors = tokens["colors"]
    lines = [
        GENERATED_HEADER,
        "pragma Singleton",
        "import QtQuick 6.8",
        "",
        "QtObject {",
        "    id: root",
        "",
        "    property bool dark: false",
        "    property bool highContrast: false",
        "",
        "    // Colors (note: accent foreground is named `textOnAccent`, never `onAccent`)",
    ]
    for key in colors["light"]:
        l_col = color_to_qml(colors["light"][key])
        d_col = color_to_qml(colors["dark"][key])
        hcl_col = color_to_qml(colors["highContrastLight"][key])
        hcd_col = color_to_qml(colors["highContrastDark"][key])
        lines.append(
            f"    readonly property color {key}: dark "
            f"? (highContrast ? {hcd_col} : {d_col}) "
            f": (highContrast ? {hcl_col} : {l_col})"
        )
    lines.append("")
    palette_str = ", ".join(f'"{c}"' for c in tokens["avatarPalette"])
    lines.append(f"    readonly property var avatarPalette: [{palette_str}]")
    lines.append("")

    lines.append("    // Desktop Typography")
    for key, spec in tokens["typography"]["desktop"].items():
        w = {"regular": "Font.Normal", "medium": "Font.Medium", "semibold": "Font.DemiBold", "bold": "Font.Bold"}[
            spec["weight"]
        ]
        lines.append(f"    readonly property real fontSize_{key}: {spec['size']}")
        lines.append(f"    readonly property real lineHeight_{key}: {spec['lineHeight']}")
        lines.append(f"    readonly property int fontWeight_{key}: {w}")
    lines.append("")

    for section, prefix in (
        ("spacing", "space_"),
        ("radii", "radius_"),
        ("avatars", "avatar_"),
        ("layout", "layout_"),
    ):
        lines.append(f"    // {section.capitalize()}")
        for k, v in tokens[section].items():
            lines.append(f"    readonly property real {prefix}{k}: {v}")
        lines.append("")

    lines.append("    // Elevation")
    for k, spec in tokens["elevation"].items():
        lines.append(f"    readonly property color shadowColor_{k}: {color_to_qml(spec['color'])}")
        lines.append(f"    readonly property real shadowBlur_{k}: {spec['blur']}")
        lines.append(f"    readonly property real shadowOffsetY_{k}: {spec['y']}")
    lines.append("")

    lines.append("    // Motion")
    for k, v in tokens["motion"].items():
        typ = "int" if isinstance(v, int) else "real"
        lines.append(f"    readonly property {typ} motion_{k}: {v}")
    lines.append("}")
    lines.append("")
    return "\n".join(lines)


def generate_qml_strings(strings_doc: dict) -> str:
    strings = strings_doc["strings"]
    lines = [
        GENERATED_HEADER,
        "pragma Singleton",
        "import QtQuick 6.8",
        "",
        "QtObject {",
    ]
    for k, v in strings.items():
        lines.append(f'    readonly property string {camel_ident(k)}: "{escape_qml_string(v)}"')
    lines.append("")
    lines.append("    function format(template, values) {")
    lines.append("        var out = template;")
    lines.append("        for (var k in values) {")
    lines.append('            out = out.split("{" + k + "}").join(String(values[k]));')
    lines.append("        }")
    lines.append("        return out;")
    lines.append("    }")
    lines.append("}")
    lines.append("")
    return "\n".join(lines)


def generate_qml_commands(commands_doc: dict) -> str:
    commands = commands_doc["commands"]
    scoped = scope_enabled(commands)
    lines = [
        GENERATED_HEADER,
        "pragma Singleton",
        "import QtQuick 6.8",
        "",
        "QtObject {",
    ]
    for c in commands:
        lines.append(
            f'    readonly property string chord_{camel_ident(c["id"])}: "{escape_qml_string(c["desktop"])}"'
        )
    lines.append("")
    lines.append("    readonly property var all: [")
    for c in commands:
        scope = f', scope: "{c.get("scope", "app")}"' if scoped else ""
        lines.append(
            f'        {{ id: "{escape_qml_string(c["id"])}", '
            f'labelKey: "{escape_qml_string(c["label_key"])}", '
            f'category: "{escape_qml_string(c["category"])}", '
            f'desktop: "{escape_qml_string(c["desktop"])}", '
            f'macos: "{escape_qml_string(c["macos"])}"{scope} }},'
        )
    lines.append("    ]")
    lines.append("}")
    lines.append("")
    return "\n".join(lines)


def generate_qml_icons(icons_doc: dict) -> str:
    icons = icons_doc["icons"]
    lines = [
        GENERATED_HEADER,
        "pragma Singleton",
        "import QtQuick 6.8",
        "",
        "QtObject {",
        '    property string basePath: "qrc:/Alkemio/icons/lucide/"',
        "",
    ]
    for sem, stem in icons.items():
        lines.append(
            f'    readonly property string {camel_ident(sem)}: basePath + "{escape_qml_string(stem)}.svg"'
        )
    lines.append("}")
    lines.append("")
    return "\n".join(lines)


# ---- Kotlin Generator ----


def generate_kotlin_assets(tokens: dict, strings_doc: dict, commands_doc: dict, icons_doc: dict) -> str:
    colors = tokens["colors"]
    lines = [
        GENERATED_HEADER,
        "package io.alkem.messenger.design",
        "",
        "object ClarityColors {",
    ]
    for variant in ("light", "dark", "highContrastLight", "highContrastDark"):
        obj_name = variant[0].upper() + variant[1:]
        lines.append(f"    object {obj_name} {{")
        for k, raw in colors[variant].items():
            lines.append(f"        const val {k}: Long = {color_to_argb_hex(raw)}L")
        lines.append("    }")
    palette_vals = ", ".join(f"{color_to_argb_hex(c)}L" for c in tokens["avatarPalette"])
    lines.append(f"    val avatarPalette: LongArray = longArrayOf({palette_vals})")
    lines.append("}")
    lines.append("")
    lines.append("object ClaritySpace {")
    for k, v in tokens["spacing"].items():
        lines.append(f"    const val {k}: Float = {v}f")
    lines.append("}")
    lines.append("")
    lines.append("object ClarityRadius {")
    for k, v in tokens["radii"].items():
        lines.append(f"    const val {k}: Float = {v}f")
    lines.append("}")
    lines.append("")
    lines.append("object ClarityAvatar {")
    for k, v in tokens["avatars"].items():
        lines.append(f"    const val {k}: Float = {v}f")
    lines.append("}")
    lines.append("")
    lines.append("object ClarityLayout {")
    for k, v in tokens["layout"].items():
        lines.append(f"    const val {k}: Float = {v}f")
    lines.append("}")
    lines.append("")
    lines.append("data class ClarityTypeToken(")
    lines.append("    val sizeSp: Float,")
    lines.append("    val lineHeightSp: Float,")
    lines.append("    val weight: Int,")
    lines.append("    val monospaced: Boolean,")
    lines.append("    val monospacedDigits: Boolean,")
    lines.append(")")
    lines.append("")
    weight_map = {"regular": 400, "medium": 500, "semibold": 600, "bold": 700}
    lines.append("object ClarityTypography {")
    for scale in ("desktop", "mobile"):
        obj_name = scale[0].upper() + scale[1:]
        lines.append(f"    object {obj_name} {{")
        for k, spec in tokens["typography"][scale].items():
            lines.append(
                f"        val {k}: ClarityTypeToken = ClarityTypeToken("
                f"sizeSp = {spec['size']}f, lineHeightSp = {spec['lineHeight']}f, "
                f"weight = {weight_map[spec['weight']]}, "
                f"monospaced = {'true' if spec['monospaced'] else 'false'}, "
                f"monospacedDigits = {'true' if spec['monospacedDigits'] else 'false'})"
            )
        lines.append("    }")
    lines.append("}")
    lines.append("")
    lines.append("data class ClarityShadowToken(")
    lines.append("    val colorArgb: Long,")
    lines.append("    val blurDp: Float,")
    lines.append("    val offsetXDp: Float,")
    lines.append("    val offsetYDp: Float,")
    lines.append(")")
    lines.append("")
    lines.append("object ClarityElevation {")
    for k, spec in tokens["elevation"].items():
        lines.append(
            f"    val {k}: ClarityShadowToken = ClarityShadowToken("
            f"colorArgb = {color_to_argb_hex(spec['color'])}L, "
            f"blurDp = {spec['blur']}f, offsetXDp = {spec['x']}f, offsetYDp = {spec['y']}f)"
        )
    lines.append("}")
    lines.append("")
    lines.append("object ClarityMotion {")
    for k, v in tokens["motion"].items():
        if isinstance(v, int):
            lines.append(f"    const val {k}: Int = {v}")
        else:
            lines.append(f"    const val {k}: Float = {v}f")
    lines.append("}")
    lines.append("")
    lines.append("object ClarityStrings {")
    for k, v in strings_doc["strings"].items():
        lines.append(f'    const val {camel_ident(k)}: String = "{escape_kotlin_string(v)}"')
    lines.append("}")
    lines.append("")
    lines.append("object ClarityIcons {")
    for sem, stem in icons_doc["icons"].items():
        lines.append(f'    const val {camel_ident(sem)}: String = "{escape_kotlin_string(stem)}"')
    lines.append("}")
    lines.append("")
    scoped = scope_enabled(commands_doc["commands"])
    lines.append("data class ClarityCommand(")
    lines.append("    val id: String,")
    lines.append("    val labelKey: String,")
    lines.append("    val category: String,")
    lines.append("    val desktopChord: String,")
    if scoped:
        lines.append("    val scope: String,")
    lines.append(")")
    lines.append("")
    lines.append("object ClarityCommands {")
    lines.append("    val all: List<ClarityCommand> = listOf(")
    for c in commands_doc["commands"]:
        scope = f', "{c.get("scope", "app")}"' if scoped else ""
        lines.append(
            f'        ClarityCommand("{escape_kotlin_string(c["id"])}", '
            f'"{escape_kotlin_string(c["label_key"])}", '
            f'"{escape_kotlin_string(c["category"])}", '
            f'"{escape_kotlin_string(c["desktop"])}"{scope}),'
        )
    lines.append("    )")
    lines.append("}")
    lines.append("")
    return "\n".join(lines)


def verify_kotlin_coverage(
    kotlin_src: str, tokens: dict, strings_doc: dict, commands_doc: dict, icons_doc: dict
) -> None:
    """Verifies in-memory generated Kotlin covers every Clarity token section and key."""
    required_objects = (
        "object ClarityColors {",
        "object ClaritySpace {",
        "object ClarityRadius {",
        "object ClarityAvatar {",
        "object ClarityLayout {",
        "object ClarityTypography {",
        "object Desktop {",
        "object Mobile {",
        "object ClarityElevation {",
        "object ClarityMotion {",
        "object ClarityStrings {",
        "object ClarityIcons {",
        "object ClarityCommands {",
    )
    for marker in required_objects:
        if marker not in kotlin_src:
            raise ValueError(f"Generated Kotlin missing {marker!r}")
    for k in tokens["colors"]["light"]:
        if f"const val {k}: Long =" not in kotlin_src:
            raise ValueError(f"Generated Kotlin missing color token {k!r}")
    for scale in ("desktop", "mobile"):
        for k in tokens["typography"][scale]:
            if f"val {k}: ClarityTypeToken =" not in kotlin_src:
                raise ValueError(f"Generated Kotlin missing typography.{scale}.{k!r}")
    for k in tokens["elevation"]:
        if f"val {k}: ClarityShadowToken =" not in kotlin_src:
            raise ValueError(f"Generated Kotlin missing elevation.{k!r}")
    for k in tokens["motion"]:
        if f"const val {k}:" not in kotlin_src:
            raise ValueError(f"Generated Kotlin missing motion.{k!r}")
    for k in strings_doc["strings"]:
        if f"const val {camel_ident(k)}: String =" not in kotlin_src:
            raise ValueError(f"Generated Kotlin missing string {k!r}")
    for sem in icons_doc["icons"]:
        if f"const val {camel_ident(sem)}: String =" not in kotlin_src:
            raise ValueError(f"Generated Kotlin missing icon {sem!r}")
    for c in commands_doc["commands"]:
        if f'ClarityCommand("{escape_kotlin_string(c["id"])}"' not in kotlin_src:
            raise ValueError(f"Generated Kotlin missing command {c['id']!r}")


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate or verify Alkemio Clarity design assets.")
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--write", action="store_true", help="Generate/overwrite all design outputs.")
    group.add_argument("--check", action="store_true", help="Verify tracked generated files are up to date (read-only).")
    args = parser.parse_args()

    tokens = json.loads(TOKENS_PATH.read_text(encoding="utf-8"))
    strings_doc = json.loads(STRINGS_PATH.read_text(encoding="utf-8"))
    commands_doc = json.loads(COMMANDS_PATH.read_text(encoding="utf-8"))
    icons_doc = json.loads(ICONS_MANIFEST_PATH.read_text(encoding="utf-8"))

    validate_inputs(tokens, strings_doc, commands_doc, icons_doc)

    tracked_outputs: dict[Path, str] = {
        SWIFT_OUT_DIR / "AlkemioClarityTokens.swift": generate_swift_tokens(tokens),
        SWIFT_OUT_DIR / "AlkemioStrings.swift": generate_swift_strings(strings_doc),
        SWIFT_OUT_DIR / "AlkemioCommands.swift": generate_swift_commands(commands_doc),
        SWIFT_OUT_DIR / "AlkemioIcons.swift": generate_swift_icons(icons_doc),
        QML_OUT_DIR / "ClarityTokens.qml": generate_qml_tokens(tokens),
        QML_OUT_DIR / "ClarityStrings.qml": generate_qml_strings(strings_doc),
        QML_OUT_DIR / "ClarityCommands.qml": generate_qml_commands(commands_doc),
        QML_OUT_DIR / "ClarityIcons.qml": generate_qml_icons(icons_doc),
    }
    kotlin_src = generate_kotlin_assets(tokens, strings_doc, commands_doc, icons_doc)
    verify_kotlin_coverage(kotlin_src, tokens, strings_doc, commands_doc, icons_doc)
    ephemeral_outputs: dict[Path, str] = {
        KOTLIN_OUT_DIR / "AlkemioClarityTokens.kt": kotlin_src,
    }

    if args.write:
        for path, content in {**tracked_outputs, **ephemeral_outputs}.items():
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(content, encoding="utf-8")
        print(
            f"Generated {len(tracked_outputs)} tracked + {len(ephemeral_outputs)} Kotlin design asset files."
        )
        return 0

    # --check mode is strictly read-only: verify tracked Swift/QML outputs byte-for-byte and
    # Kotlin full-section coverage in memory without writing to disk.
    stale: list[Path] = []
    for path, expected in tracked_outputs.items():
        if not path.exists() or path.read_text(encoding="utf-8") != expected:
            stale.append(path)

    if stale:
        print("ERROR: Generated design assets are out of date. Run: python3 scripts/gen-design-assets.py --write", file=sys.stderr)
        for p in stale:
            print(f"  - {p.relative_to(ROOT)}", file=sys.stderr)
        return 1

    print(
        f"design assets OK: {len(tokens['colors']['light'])} colors × 4 themes, "
        f"{len(icons_doc['icons'])} Lucide icons, {len(tracked_outputs)} tracked Swift/QML files + Kotlin full coverage verified."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
