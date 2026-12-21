import AlkemioFFI
import SwiftUI

/// Contextual floating Style Inspector card for the Native Editable Whiteboard (`WP-COLLAB-3b`).
///
/// Shown on the left side of the canvas ONLY when `session.shouldShowStyleInspector` is true
/// (editable session AND either elements are selected or a drawing tool is active).
/// Displays `ClarityStrings.boardStyleMixed` (`"Mixed"`) whenever a field differs across selection.
public struct WhiteboardStyleInspectorView: View {
    @Bindable public var session: WhiteboardDocumentSession
    @Environment(\.colorScheme) private var colorScheme
    @State private var draftOpacity: Double?

    public init(session: WhiteboardDocumentSession) {
        self.session = session
    }

    private static let strokeSwatches: [(label: String, hex: String)] = [
        ("Ink", "#1e1e1e"),
        ("Teal", "#0b7285"),
        ("Crimson", "#e03131"),
        ("Forest", "#2f9e44"),
        ("Blue", "#1971c2"),
        ("Amber", "#f08c00"),
    ]

    private static let fillSwatches: [(label: String, hex: String)] = [
        ("Transparent", "transparent"),
        ("Sky", "#e0f2fe"),
        ("Mint", "#b2f2bb"),
        ("Rose", "#ffc9c9"),
        ("Blue", "#a5d8ff"),
        ("Butter", "#ffec99"),
    ]

    public var body: some View {
        let ui = session.ui
        let style = ui?.style ?? BoardStyleSummary(
            values: Self.emptyPatch(),
            mixed: []
        )
        let mixed = Set(style.mixed)
        let values = style.values
        let hasSelection = (ui?.selectionCount ?? 0) > 0

        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                // 1. Stroke Color
                sectionHeader(ClarityStrings.boardStyleStroke, isMixed: mixed.contains(.strokeColor))
                swatchRow(swatches: Self.strokeSwatches, selectedHex: values.strokeColor) { hex in
                    var patch = Self.emptyPatch()
                    patch.strokeColor = hex
                    session.sendCommand(.setStyle(patch: patch))
                }

                // 2. Background / Fill Color
                sectionHeader(ClarityStrings.boardStyleFill, isMixed: mixed.contains(.backgroundColor))
                swatchRow(swatches: Self.fillSwatches, selectedHex: values.backgroundColor) { hex in
                    var patch = Self.emptyPatch()
                    patch.backgroundColor = hex
                    session.sendCommand(.setStyle(patch: patch))
                }

                // 3. Fill Style (Solid / Hachure / Cross-Hatch / Zigzag)
                sectionHeader("Fill Style", isMixed: mixed.contains(.fillStyle))
                HStack(spacing: 4) {
                    fillStyleButton("Solid", style: .solid, active: values.fillStyle == .solid)
                    fillStyleButton("Hatch", style: .hachure, active: values.fillStyle == .hachure)
                    fillStyleButton("Cross", style: .crossHatch, active: values.fillStyle == .crossHatch)
                    fillStyleButton("Zigzag", style: .zigzag, active: values.fillStyle == .zigzag)
                }

                // 4. Stroke Width & Stroke Style
                sectionHeader(ClarityStrings.boardStyleWidth, isMixed: mixed.contains(.strokeWidth))
                HStack(spacing: 6) {
                    widthButton(label: "S", width: 1.0, active: values.strokeWidth == 1.0)
                    widthButton(label: "M", width: 2.0, active: values.strokeWidth == 2.0)
                    widthButton(label: "L", width: 4.0, active: values.strokeWidth == 4.0)
                }

                sectionHeader(ClarityStrings.boardStyleDash, isMixed: mixed.contains(.strokeStyle))
                HStack(spacing: 6) {
                    dashButton("Solid", style: .solid, active: values.strokeStyle == .solid)
                    dashButton("Dash", style: .dashed, active: values.strokeStyle == .dashed)
                    dashButton("Dot", style: .dotted, active: values.strokeStyle == .dotted)
                }

                // 5. Sloppiness & Corners
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        sectionHeader(ClarityStrings.boardStyleSloppiness, isMixed: mixed.contains(.roughness))
                        HStack(spacing: 4) {
                            roughnessButton("0", value: 0.0, active: values.roughness == 0.0)
                            roughnessButton("1", value: 1.0, active: values.roughness == 1.0)
                            roughnessButton("2", value: 2.0, active: values.roughness == 2.0)
                        }
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        sectionHeader(ClarityStrings.boardStyleCorners, isMixed: mixed.contains(.rounded))
                        HStack(spacing: 4) {
                            cornersButton("Sharp", rounded: false, active: values.rounded == false)
                            cornersButton("Round", rounded: true, active: values.rounded == true)
                        }
                    }
                }

                // 6. Opacity (Rust scale: 0...100, committed once on drag end; no `step:` so macOS renders no tick marks)
                let committedOpacity = min(100.0, max(10.0, values.opacity ?? 100.0))
                let displayOpacity = draftOpacity ?? committedOpacity
                HStack {
                    sectionHeader(ClarityStrings.boardStyleOpacity, isMixed: mixed.contains(.opacity) && draftOpacity == nil)
                    Spacer()
                    if !mixed.contains(.opacity) || draftOpacity != nil {
                        Text("\(Int(displayOpacity.rounded()))%")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    }
                }
                Slider(
                    value: Binding(
                        get: { displayOpacity },
                        set: { draftOpacity = $0 }
                    ),
                    in: 10...100,
                    onEditingChanged: { editing in
                        if !editing, let finalVal = draftOpacity {
                            draftOpacity = nil
                            var patch = Self.emptyPatch()
                            patch.opacity = finalVal.rounded()
                            session.sendCommand(.setStyle(patch: patch))
                        }
                    }
                )
                .tint(ClarityTokens.Colors.accent)
                .controlSize(.small)

                // 7. Arrow Type & Arrowheads (shown for arrow tool or when arrow style present)
                if session.activeTool == .arrow || values.arrowType != nil || mixed.contains(.arrowType) {
                    sectionHeader(ClarityStrings.boardStyleArrowType, isMixed: mixed.contains(.arrowType))
                    HStack(spacing: 6) {
                        arrowTypeButton(.boardArrowStraight, type: .straight, active: values.arrowType == .straight)
                        arrowTypeButton(.boardArrowCurved, type: .curved, active: values.arrowType == .curved)
                        arrowTypeButton(.boardArrowElbow, type: .elbow, active: values.arrowType == .elbow)
                    }

                    sectionHeader(ClarityStrings.boardStyleArrowheads, isMixed: mixed.contains(.endArrowhead))
                    HStack(spacing: 6) {
                        arrowheadButton("None", head: BoardArrowhead.none, active: values.endArrowhead == BoardArrowhead.none)
                        arrowheadButton("Arrow", head: .arrow, active: values.endArrowhead == .arrow)
                        arrowheadButton("Dot", head: .dot, active: values.endArrowhead == .dot)
                    }

                    if session.selectedElbowId != nil && !session.selectedElbowInteriorSegments.isEmpty {
                        sectionHeader("Elbow Segments", isMixed: false)
                        HStack(spacing: 6) {
                            chipButton("Pin Mid", active: false) {
                                session.pinMiddleElbowSegment()
                            }
                            chipButton("Reset Pins", active: false) {
                                session.resetElbowPins()
                            }
                            .disabled(session.selectedElbowPinnedSegments.isEmpty)
                            .opacity(session.selectedElbowPinnedSegments.isEmpty ? 0.45 : 1.0)
                        }
                    }
                }

                // 7b. Image Crop controls driven by authoritative `BoardUiState.selectedImageId`
                if let imgId = session.selectedImageId {
                    sectionHeader("Image Crop", isMixed: false)
                    HStack(spacing: 6) {
                        chipButton("Crop 80%", active: false) {
                            let natural = session.selectedImageNaturalSize(for: imgId)
                            let nw = max(1.0, Double(natural.width))
                            let nh = max(1.0, Double(natural.height))
                            let crop = BoardImageCrop(
                                x: nw * 0.1,
                                y: nh * 0.1,
                                width: nw * 0.8,
                                height: nh * 0.8,
                                naturalWidth: nw,
                                naturalHeight: nh
                            )
                            session.setImageCrop(elementId: imgId, crop: crop)
                        }
                        chipButton("Reset Crop", active: false) {
                            session.setImageCrop(elementId: imgId, crop: nil)
                        }
                        .disabled(session.selectedImageCrop == nil)
                        .opacity(session.selectedImageCrop == nil ? 0.45 : 1.0)
                    }
                }

                // 8. Typography (shown for text tool or when text style present)
                if session.activeTool == .text || values.fontSize != nil || mixed.contains(.fontSize) || mixed.contains(.fontFamily) {
                    sectionHeader(ClarityStrings.boardStyleTextSize, isMixed: mixed.contains(.fontSize) || mixed.contains(.fontFamily))
                    HStack(spacing: 4) {
                        fontButton("Hand", family: 1, active: values.fontFamily == 1)
                        fontButton("Sans", family: 2, active: values.fontFamily == 2)
                        fontButton("Mono", family: 3, active: values.fontFamily == 3)
                    }
                    HStack(spacing: 4) {
                        fontSizeButton("S", size: 16, active: values.fontSize == 16)
                        fontSizeButton("M", size: 20, active: values.fontSize == 20)
                        fontSizeButton("L", size: 28, active: values.fontSize == 28)
                        fontSizeButton("XL", size: 36, active: values.fontSize == 36)
                    }
                }

                // 9. Selection Actions (Arrange, Group/Ungroup, Duplicate, Lock, Delete)
                if hasSelection {
                    Divider()
                    sectionHeader("Arrange", isMixed: false)
                    HStack(spacing: 6) {
                        actionIconButton(.boardBack, help: ClarityStrings.boardArrangeBack) {
                            session.sendCommand(.sendToBack)
                        }
                        actionIconButton(.actionChevronDown, help: ClarityStrings.boardArrangeBackward) {
                            session.sendCommand(.sendBackward)
                        }
                        actionIconButton(.actionChevronUp, help: ClarityStrings.boardArrangeForward) {
                            session.sendCommand(.bringForward)
                        }
                        actionIconButton(.boardFront, help: ClarityStrings.boardArrangeFront) {
                            session.sendCommand(.bringToFront)
                        }
                    }

                    HStack(spacing: 6) {
                        if ui?.grouped == true {
                            actionIconButton(.boardUngroup, help: ClarityStrings.boardUngroup) {
                                session.sendCommand(.ungroupSelection)
                            }
                        } else {
                            actionIconButton(.boardGroup, help: ClarityStrings.boardGroup) {
                                session.sendCommand(.groupSelection)
                            }
                        }
                        actionIconButton(.boardDuplicate, help: ClarityStrings.boardDuplicate) {
                            session.sendCommand(.duplicateSelection)
                        }
                        actionIconButton(.boardLock, help: ClarityStrings.boardLock, active: ui?.locked == true) {
                            session.sendCommand(.toggleLockSelection)
                        }
                        actionIconButton(.boardDelete, help: ClarityStrings.boardDelete, destructive: true) {
                            session.sendCommand(.deleteSelection)
                        }
                    }
                }
            }
            .padding(12)
        }
        .frame(width: 224)
        .frame(maxHeight: 560)
        .background(ClarityTokens.Colors.surfaceOverlay, in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
        )
        .shadow(color: ClarityTokens.Elevation.e2.color, radius: ClarityTokens.Elevation.e2.radius, x: 0, y: 4)
    }

    // MARK: - Subcomponents

    private func sectionHeader(_ title: String, isMixed: Bool) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(ClarityTokens.Colors.textSecondary)
            if isMixed {
                Text(ClarityStrings.boardStyleMixed)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(
                        colorScheme == .dark ? ClarityTokens.Colors.textPrimary : ClarityTokens.Colors.accent
                    )
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(ClarityTokens.Colors.surfaceSelected, in: Capsule(style: .circular))
            }
        }
    }

    /// Unselected swatch outline meeting >= 3:1 contrast against the inspector panel in both Light & Dark.
    private var unselectedSwatchBorder: Color {
        colorScheme == .dark
            ? Color(red: 154.0 / 255.0, green: 163.0 / 255.0, blue: 173.0 / 255.0)
            : Color(red: 107.0 / 255.0, green: 114.0 / 255.0, blue: 128.0 / 255.0)
    }

    private func swatchRow(
        swatches: [(label: String, hex: String)],
        selectedHex: String?,
        onSelect: @escaping (String) -> Void
    ) -> some View {
        HStack(spacing: 6) {
            ForEach(swatches, id: \.hex) { swatch in
                let isSelected = selectedHex?.lowercased() == swatch.hex.lowercased()
                Button {
                    onSelect(swatch.hex)
                } label: {
                    ZStack {
                        if swatch.hex == "transparent" {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(ClarityTokens.Colors.surfaceRaised)
                                .overlay(
                                    Path { p in
                                        p.move(to: CGPoint(x: 4, y: 18))
                                        p.addLine(to: CGPoint(x: 18, y: 4))
                                    }
                                    .stroke(ClarityTokens.Colors.danger, lineWidth: 1.5)
                                )
                        } else {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color(cgColor: AKDLRenderer.cgColor(fromHex: swatch.hex, fallbackIsDark: false)))
                        }
                    }
                    .frame(width: 20, height: 20)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .strokeBorder(unselectedSwatchBorder, lineWidth: 1)
                    )
                    .padding(3)
                    .background(
                        RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                            .fill(isSelected ? ClarityTokens.Colors.surfaceOverlay : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                            .strokeBorder(
                                isSelected ? ClarityTokens.Colors.textPrimary : Color.clear,
                                lineWidth: 2
                            )
                    )
                }
                .buttonStyle(.plain)
                .help(swatch.label)
                .accessibilityLabel(swatch.label)
            }
        }
    }

    private func chipButton(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        let activeText: Color = colorScheme == .dark ? ClarityTokens.Colors.textPrimary : ClarityTokens.Colors.accent
        return Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? activeText : ClarityTokens.Colors.textPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .background(
                    active ? ClarityTokens.Colors.surfaceSelected : ClarityTokens.Colors.surfaceRaised,
                    in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                        .strokeBorder(active ? ClarityTokens.Colors.accent : ClarityTokens.Colors.separator, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    private func fillStyleButton(_ title: String, style: BoardFillStyle, active: Bool) -> some View {
        chipButton(title, active: active) {
            var patch = Self.emptyPatch()
            patch.fillStyle = style
            session.sendCommand(.setStyle(patch: patch))
        }
    }

    private func widthButton(label: String, width: Double, active: Bool) -> some View {
        chipButton(label, active: active) {
            var patch = Self.emptyPatch()
            patch.strokeWidth = width
            session.sendCommand(.setStyle(patch: patch))
        }
    }

    private func dashButton(_ title: String, style: BoardStrokeStyle, active: Bool) -> some View {
        chipButton(title, active: active) {
            var patch = Self.emptyPatch()
            patch.strokeStyle = style
            session.sendCommand(.setStyle(patch: patch))
        }
    }

    private func roughnessButton(_ title: String, value: Double, active: Bool) -> some View {
        chipButton(title, active: active) {
            var patch = Self.emptyPatch()
            patch.roughness = value
            session.sendCommand(.setStyle(patch: patch))
        }
    }

    private func cornersButton(_ title: String, rounded: Bool, active: Bool) -> some View {
        chipButton(title, active: active) {
            var patch = Self.emptyPatch()
            patch.rounded = rounded
            session.sendCommand(.setStyle(patch: patch))
        }
    }

    private func arrowTypeButton(_ icon: ClarityIcon, type: BoardArrowType, active: Bool) -> some View {
        Button {
            var patch = Self.emptyPatch()
            patch.arrowType = type
            session.sendCommand(.setStyle(patch: patch))
        } label: {
            ClarityIconView(icon, size: 14, lineWidth: 1.75)
                .foregroundStyle(active ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(
                    active ? ClarityTokens.Colors.surfaceSelected : ClarityTokens.Colors.surfaceRaised,
                    in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                )
        }
        .buttonStyle(.plain)
    }

    private func arrowheadButton(_ title: String, head: BoardArrowhead, active: Bool) -> some View {
        chipButton(title, active: active) {
            var patch = Self.emptyPatch()
            patch.endArrowhead = head
            session.sendCommand(.setStyle(patch: patch))
        }
    }

    private func fontButton(_ title: String, family: UInt16, active: Bool) -> some View {
        chipButton(title, active: active) {
            var patch = Self.emptyPatch()
            patch.fontFamily = family
            session.sendCommand(.setStyle(patch: patch))
        }
    }

    private func fontSizeButton(_ title: String, size: Double, active: Bool) -> some View {
        chipButton(title, active: active) {
            var patch = Self.emptyPatch()
            patch.fontSize = size
            session.sendCommand(.setStyle(patch: patch))
        }
    }

    private func actionIconButton(
        _ icon: ClarityIcon,
        help: String,
        active: Bool = false,
        destructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ClarityIconView(icon, size: 14, lineWidth: 1.75)
                .foregroundStyle(
                    destructive ? ClarityTokens.Colors.danger
                        : (active ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textPrimary)
                )
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .background(
                    active ? ClarityTokens.Colors.surfaceSelected : ClarityTokens.Colors.surfaceRaised,
                    in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    public static func emptyPatch() -> BoardStylePatch {
        BoardStylePatch(
            strokeColor: nil,
            backgroundColor: nil,
            strokeWidth: nil,
            strokeStyle: nil,
            fillStyle: nil,
            roughness: nil,
            rounded: nil,
            opacity: nil,
            fontFamily: nil,
            fontSize: nil,
            textAlign: nil,
            startArrowhead: nil,
            endArrowhead: nil,
            arrowType: nil
        )
    }
}
