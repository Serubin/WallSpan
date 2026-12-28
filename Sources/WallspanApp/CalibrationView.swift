// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit
import SwiftUI

/// Asks the calibration view to take the keyboard back, so the arrow keys act on the display
/// just clicked even when a text field had focus.
final class CalibrationFocus: ObservableObject {
    @Published private(set) var requests = 0

    func request() { requests += 1 }
}

/// The calibration controls. Small on purpose: what is being judged is on the screens
/// behind it, so this must not become the thing being looked at.
struct CalibrationView: View {
    @ObservedObject var model: CalibrationModel
    /// Read only, for the wallpaper drawn in the band.
    @ObservedObject var library: WallpaperLibrary
    @ObservedObject var focus: CalibrationFocus
    var onDone: () -> Void

    @FocusState private var keyboardFocused: Bool

    private static let steps: [Double] = [1, 2, 5, 10, 20, 50]
    private static let hairline = Color(nsColor: .separatorColor)

    private var mode: CalibrationText.Mode {
        CalibrationText.mode(layout: model.layout, failure: model.failure)
    }

    var body: some View {
        let mode = mode
        VStack(spacing: 0) {
            band(mode)
            banners(mode)
            VStack(alignment: .leading, spacing: 12) {
                if mode == .single || mode == .several { card(mode) }
                if mode == .several {
                    Text("You can also drag a screen, or use the arrow keys. "
                         + "Hold Option with up or down to change the size.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                footer(mode)
            }
            .padding(.horizontal, 20).padding(.vertical, 16)
        }
        .frame(width: 560)
        .background(Color(nsColor: .windowBackgroundColor))
        // The window is driven by the arrow keys, so it has to hold focus without the user
        // clicking into a field first.
        .focusable()
        .focused($keyboardFocused)
        .onAppear { keyboardFocused = true }
        .onChange(of: focus.requests) { keyboardFocused = true }
        .onKeyPress(.leftArrow, phases: [.down, .repeat]) { arrow($0, dx: -1) }
        .onKeyPress(.rightArrow, phases: [.down, .repeat]) { arrow($0, dx: 1) }
        .onKeyPress(.upArrow, phases: [.down, .repeat]) { arrow($0, dy: 1) }
        .onKeyPress(.downArrow, phases: [.down, .repeat]) { arrow($0, dy: -1) }
    }

    /// ⌥↑/⌥↓ scale, plain arrows nudge. Arrow keys also carry `.numericPad` and `.function`.
    private func arrow(_ press: KeyPress, dx: Double = 0, dy: Double = 0) -> KeyPress.Result {
        if press.modifiers.contains(.option) {
            guard dy != 0 else { return .ignored }
            model.scaleBy(percent: dy > 0 ? 0.1 : -0.1)
            return .handled
        }
        guard model.canCalibrate else { return .ignored }
        model.nudge(dx: dx * model.stepPx, dy: dy * model.stepPx)
        return .handled
    }

    // MARK: - band

    private func band(_ mode: CalibrationText.Mode) -> some View {
        DarkBand(title: "Calibrate Displays", leadingInset: 32, spacing: 16, bottomPadding: 18) {
            HStack(alignment: .center, spacing: 24) {
                StageView(
                    current: library.current, layout: model.layout,
                    selected: mode == .loading ? nil : model.selected?.uuid,
                    onSelect: mode == .several ? { model.selectedUUID = $0; focus.request() } : nil)
                    .frame(width: mode == .several ? 306 : 160, height: 96)
                VStack(alignment: .leading, spacing: 2) {
                    Text(bandName(mode))
                        .font(.system(size: 17, weight: .semibold)).lineLimit(1)
                    if let display = model.selected, mode == .several {
                        Text(CalibrationText.role(for: display.uuid, anchor: model.anchorUUID))
                            .foregroundStyle(Color(white: 0.8))
                    }
                    if let display = model.selected, mode == .single || mode == .several {
                        Text(CalibrationText.sizeLine(for: display))
                            .font(.system(size: 12)).foregroundStyle(Color(white: 0.8))
                            .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 3)
        }
    }

    private func bandName(_ mode: CalibrationText.Mode) -> String {
        switch mode {
        case .loading: return "Reading displays…"
        case .unreadable: return "Displays unavailable"
        case .noDisplays: return "No displays"
        case .single, .several: return model.selected?.name ?? ""
        }
    }

    /// Inset to line up with the body below, which sits 20 pt in.
    @ViewBuilder
    private func banners(_ mode: CalibrationText.Mode) -> some View {
        if mode == .single {
            Text("Only one display is connected. Connect another to line up the picture between them.")
                .padding(.horizontal, 10).noticeStyle()
        }
        if mode == .noDisplays {
            Text("wallspan reported no displays.").padding(.horizontal, 10).noticeStyle()
        }
        if let failure = model.failure {
            Label(failure, systemImage: "exclamationmark.triangle.fill")
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10).noticeStyle()
        }
    }

    // MARK: - rows

    private func card(_ mode: CalibrationText.Mode) -> some View {
        VStack(spacing: 0) {
            if mode == .several {
                positionRow
                Divider()
            }
            sizeRow(single: mode == .single)
            if mode == .several {
                gaps
            }
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Self.hairline, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func row<Trailing: View>(
        _ icon: CalibrationIcon, _ title: String, _ hint: String,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 14) {
            icon.frame(width: 44, height: 44).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(hint).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
    }

    private var positionRow: some View {
        row(.position, "Position", "Slanted lines break at the gap? Move the picture until they meet.") {
            HStack(spacing: 10) {
                arrowPad
                Picker("Move by", selection: $model.stepPx) {
                    ForEach(Self.steps, id: \.self) { Text("\(Int($0)) px").tag($0) }
                }
                .labelsHidden()
                .accessibilityLabel("Move by")
                .frame(width: 74)
            }
        }
    }

    private var arrowPad: some View {
        Grid(horizontalSpacing: 3, verticalSpacing: 3) {
            GridRow {
                Color.clear.frame(width: 30, height: 28)
                padButton("chevron.up", "Move up") { model.nudge(dx: 0, dy: model.stepPx) }
                Color.clear.frame(width: 30, height: 28)
            }
            GridRow {
                padButton("chevron.left", "Move left") { model.nudge(dx: -model.stepPx, dy: 0) }
                padButton("chevron.down", "Move down") { model.nudge(dx: 0, dy: -model.stepPx) }
                padButton("chevron.right", "Move right") { model.nudge(dx: model.stepPx, dy: 0) }
            }
        }
    }

    private func padButton(_ symbol: String, _ label: String, _ action: @escaping () -> Void)
        -> some View
    {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                .frame(width: 30, height: 28)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private func sizeRow(single: Bool) -> some View {
        if let display = model.selected {
            let hint = single
                ? "Correct it now if it’s wrong. It’s used once you connect a second display."
                : "Lines meet but the circles don’t? Change the size."
            VStack(alignment: .leading, spacing: 0) {
                row(.size, "Size", hint) {
                    HStack(spacing: 6) {
                        Button { model.scaleBy(percent: -0.1) } label: {
                            Image(systemName: "minus").font(.system(size: 11, weight: .semibold))
                                .frame(width: 30, height: 28)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Slightly smaller")
                        .help("0.1% smaller (⌥↓)")
                        // A new field per display, so text read for one is never committed to another.
                        PPIField(value: display.ppi) { model.setPPI($0) }
                            .id(display.uuid)
                        Button { model.scaleBy(percent: 0.1) } label: {
                            Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                                .frame(width: 30, height: 28)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Slightly larger")
                        .help("0.1% larger (⌥↑)")
                        Text("PPI").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                if display.sizeWasCorrected, display.reportedSizeMM.count > 1 {
                    Text(String(format: "Panel reports %.1f × %.1f mm; corrected to square"
                                + " pixels.", display.reportedSizeMM[0], display.reportedSizeMM[1]))
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, 16).padding(.bottom, 10)
                }
                if display.densitySuspect {
                    Text("Still non-square — set the real size with `layout size`.")
                        .font(.caption).foregroundStyle(.orange)
                        .padding(.horizontal, 16).padding(.bottom, 10)
                }
            }
        }
    }

    private var gaps: some View {
        let list = model.layout?.gaps ?? []
        return VStack(spacing: 0) {
            ForEach(list) { gap in
                Divider()
                HStack(spacing: 12) {
                    Text(CalibrationText.gapTitle(gap, count: list.count))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text(model.gapDescription(gap))
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
            }
            if model.layout?.calibrated == false {
                Text("Not measured yet — panels are treated as edge to edge.")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.bottom, 10)
            }
        }
    }

    // MARK: - footer

    private func footer(_ mode: CalibrationText.Mode) -> some View {
        HStack(spacing: 8) {
            if mode == .single || mode == .several {
                Button("Reset", action: model.reset)
                    .disabled(model.busy)
                    .help("Back to edge-to-edge, seeded from what each display reports.")
            }
            if model.busy {
                ProgressView().controlSize(.small)
                Text("Working…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if mode == .unreadable || mode == .noDisplays {
                Button("Try Again", action: model.refresh).disabled(model.busy)
            }
            if mode == .several {
                Button("Align in System Settings…", action: confirmArrange)
                    .disabled(model.busy)
                    .help("Push the calibrated vertical offsets into the macOS display "
                          + "arrangement, which decides where the cursor crosses between "
                          + "screens.")
            }
            Button("Done", action: onDone).keyboardShortcut(.defaultAction)
        }
    }

    // MARK: - arranging

    /// Asks first, alone among the controls here: this rewrites macOS's own arrangement,
    /// which `layout reset` cannot undo. Shows deltas and residuals, not "are you sure".
    private func confirmArrange() {
        model.planArrange { plan in
            guard let plan else { return }
            guard !plan.targets.isEmpty, plan.targets.contains(where: { $0.delta != 0 }) else {
                notice("Nothing to align",
                       plan.targets.isEmpty
                           ? "Arranging moves displays relative to the main one, so it needs "
                             + "a second display."
                           : "The macOS arrangement already matches your calibration.")
                return
            }

            var body = plan.targets.map { target -> String in
                let sign = target.delta >= 0 ? "+" : ""
                var line = "\(target.name): move \(sign)\(target.delta) pt"
                if target.hasResidual {
                    line += String(format: "\n    %+.1f pt of density mismatch remains at the "
                                   + "top of the overlap, %+.1f at the bottom",
                                   target.residualTopPt, target.residualBottomPt)
                }
                return line
            }.joined(separator: "\n")

            if plan.targets.contains(where: { $0.hasResidual }) {
                body += "\n\nPanels of differing density cannot agree at every height, so "
                    + "that remainder can only be centred, not removed."
            }
            body += "\n\nThis changes your macOS display arrangement permanently."

            let alert = NSAlert()
            alert.messageText = "Align displays vertically?"
            alert.informativeText = body
            alert.addButton(withTitle: "Align")
            alert.addButton(withTitle: "Cancel")
            if plan.canRevert { alert.addButton(withTitle: "Revert to Saved") }

            Self.present(alert) { response in
                switch response {
                case .alertFirstButtonReturn:
                    model.applyArrange { done in
                        guard done?.applied == true else { return }
                        notice("Aligned", "Your previous arrangement was saved. Reopen this "
                               + "window and choose Revert to Saved to put it back.")
                    }
                case .alertThirdButtonReturn:
                    model.revertArrange { _ in
                        notice("Reverted", "The arrangement macOS had before wallspan "
                               + "touched it has been restored.")
                    }
                default:
                    break
                }
            }
        }
    }

    private func notice(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        Self.present(alert)
    }

    /// As a sheet on the controls: a free-standing alert runs at modal-panel level, under the
    /// overlay.
    private static func present(
        _ alert: NSAlert, then done: @escaping (NSApplication.ModalResponse) -> Void = { _ in }
    ) {
        guard let controls = NSApp.windows.first(where: {
            $0.level == CalibrationLevel.controls && $0.isVisible
        }) else { return done(alert.runModal()) }
        alert.beginSheetModal(for: controls, completionHandler: done)
    }

}

/// Commits on Return or focus loss, never per keystroke — each commit is a CLI call.
private struct PPIField: View {
    let value: Double
    let commit: (Double) -> Void

    @State private var text: String = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text)
            .frame(width: 66)
            .multilineTextAlignment(.trailing)
            .accessibilityLabel("Pixels per inch")
            .focused($focused)
            .onSubmit(send)
            .onChange(of: focused) { _, isFocused in if !isFocused { send() } }
            .onAppear { text = String(format: "%.2f", value) }
            // A scale step rewrites the field, but not while it is being typed in.
            .onChange(of: value) { _, new in
                if !focused { text = String(format: "%.2f", new) }
            }
    }

    private func send() {
        guard let entered = Double(text.trimmingCharacters(in: .whitespaces)), entered > 1,
              abs(entered - value) > 0.001
        else {
            text = String(format: "%.2f", value)
            return
        }
        commit(entered)
    }
}

/// The small picture beside a row: what the test pattern looks like when that axis is wrong.
enum CalibrationIcon: View {
    case position, size

    var body: some View {
        Canvas { context, _ in
            func line(_ a: CGPoint, _ b: CGPoint, _ color: Color) {
                var path = Path()
                path.move(to: a)
                path.addLine(to: b)
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 2.4))
            }
            func arc(center: CGPoint, radius: Double, from: Double, to: Double) {
                var path = Path()
                let steps = 48
                for i in 0...steps {
                    let angle = (from + (to - from) * Double(i) / Double(steps)) * .pi / 180
                    let point = CGPoint(x: center.x + radius * cos(angle),
                                        y: center.y + radius * sin(angle))
                    if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                context.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: 2.4))
            }
            switch self {
            case .position:
                let yellow = Color(red: 1, green: 0.85, blue: 0.2)
                let green = Color(red: 0.2, green: 1, blue: 0.75)
                line(CGPoint(x: 6, y: 32), CGPoint(x: 20, y: 24), yellow)
                line(CGPoint(x: 24, y: 15), CGPoint(x: 38, y: 7), yellow)
                line(CGPoint(x: 6, y: 12), CGPoint(x: 20, y: 20), green)
                line(CGPoint(x: 24, y: 29), CGPoint(x: 38, y: 37), green)
            case .size:
                arc(center: CGPoint(x: 20, y: 22), radius: 12, from: 270, to: 90)
                arc(center: CGPoint(x: 24, y: 22), radius: 15, from: -90, to: 90)
            }
        }
        .background(Color(red: 0.063, green: 0.078, blue: 0.114))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
