import SwiftUI
import AppKit

enum JColor {
    static let paper = Color(red: 0.965, green: 0.957, blue: 0.937)
    static let surface = Color(red: 0.988, green: 0.984, blue: 0.973)
    static let ink = Color(red: 0.090, green: 0.086, blue: 0.078)
    static let secondary = Color(red: 0.400, green: 0.380, blue: 0.345)
    static let muted = Color(red: 0.520, green: 0.500, blue: 0.465)
    static let hairline = Color(red: 0.870, green: 0.850, blue: 0.810)
    static let accent = Color(red: 0.180, green: 0.370, blue: 0.310)
}

struct OnboardingView: View {
    @ObservedObject var state: AppState
    let onStart: () -> Void
    let onStop: () -> Void
    let onCalibrate: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            hero.padding(.top, 24)
            permissions.padding(.top, 22)
            eyeTracking.padding(.top, 14)
            Spacer(minLength: 16)
            footer
        }
        .padding(.horizontal, 40)
        .padding(.top, 42)
        .padding(.bottom, 26)
        .frame(width: 760, height: 744)
        .background(JColor.paper)
        .onAppear {
            state.refresh()
            state.startPolling()
        }
        .onDisappear { state.stopPolling() }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("JUNE")
                .font(.system(size: 19, weight: .semibold, design: .serif))
                .foregroundStyle(JColor.ink)
            Spacer()
            Text("Local \u{00B7} v0.1")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(JColor.muted)
        }
    }

    // MARK: - Hero

    private var hero: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Control your Mac\nwithout reaching for it.")
                .font(.system(size: 39, weight: .regular, design: .serif))
                .foregroundStyle(JColor.ink)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)

            Text("Speak and glance. JUNE does the rest, and everything stays on this Mac.")
                .font(.system(size: 14))
                .foregroundStyle(JColor.secondary)
                .lineSpacing(3)
                .frame(maxWidth: 560, alignment: .leading)
        }
    }

    // MARK: - Permissions

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionLabel("Permissions")

            VStack(spacing: 0) {
                permissionRow(.microphone, symbol: "mic",
                              title: "Microphone",
                              detail: "Hears your voice. Audio is never saved.")
                divider
                permissionRow(.speech, symbol: "waveform",
                              title: "Speech",
                              detail: "Turns speech into words on this Mac, not on a server.")
                divider
                permissionRow(.accessibility, symbol: "cursorarrow",
                              title: "Accessibility",
                              detail: "Lets JUNE click, close and type for you.")
                divider
                permissionRow(.camera, symbol: "eye",
                              title: "Camera",
                              detail: "Finds your eyes for pointing. Frames are discarded.")
            }
            .background(JColor.surface)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(JColor.hairline, lineWidth: 1)
            )
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(JColor.hairline)
            .frame(height: 1)
            .padding(.leading, 54)
    }

    private func permissionRow(_ kind: Kind, symbol: String, title: String, detail: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(JColor.secondary)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(JColor.ink)
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(JColor.secondary)
            }

            Spacer(minLength: 12)
            permissionControl(kind)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
        .frame(minHeight: 58)
    }

    @ViewBuilder
    private func permissionControl(_ kind: Kind) -> some View {
        switch status(kind) {
        case .granted:
            HStack(spacing: 6) {
                Circle().fill(JColor.accent).frame(width: 5, height: 5)
                Text("On")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(JColor.accent)
            }
        case .unknown, .denied:
            // Show "Allow" whenever a permission is not yet on; if enabled in
            // System Settings it flips live to "On", otherwise stays "Allow".
            Button("Allow") { request(kind) }
                .buttonStyle(QuietButtonStyle())
        }
    }

    // MARK: - Eye tracking

    private var eyeTracking: some View {
        VStack(spacing: 0) {
            HStack(spacing: 18) {
                GazeDiagram()
                    .frame(width: 132, height: 52)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Eye tracking")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(JColor.ink)
                    Text(state.calibrated
                         ? "Calibrated \u{00B7} \(state.calibrationPoints.formatted()) frames \u{00B7} \(Int((state.calibrationError * 100).rounded()))% error"
                         : "One test \u{00B7} 20 gaze targets")
                        .font(.system(size: 12))
                        .foregroundStyle(JColor.secondary)
                }

                Spacer(minLength: 12)

                VStack(alignment: .trailing, spacing: 5) {
                    Button(state.calibrated ? "Recalibrate" : "Calibrate") { onCalibrate() }
                        .buttonStyle(QuietButtonStyle())
                        .disabled(state.camera != .granted)
                        .opacity(state.camera == .granted ? 1 : 0.4)
                    if state.camera != .granted {
                        Text("Camera needed")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(JColor.muted)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Rectangle()
                .fill(JColor.hairline)
                .frame(height: 1)
                .padding(.leading, 18)

            pointerPicker
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
        }
        .background(JColor.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(JColor.hairline, lineWidth: 1)
        )
    }

    private var pointerPicker: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Gaze pointer")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(JColor.ink)
                Text(state.pointerStyle.title)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(JColor.secondary)
            }
            .frame(width: 158, alignment: .leading)

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                ForEach(GazePointerStyle.allCases, id: \.self) { style in
                    Button {
                        state.pointerStyle = style
                    } label: {
                        PointerSwatch(style: style, selected: state.pointerStyle == style)
                    }
                    .buttonStyle(.plain)
                    .help(style.title)
                }
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(alignment: .bottom, spacing: 24) {
            VStack(alignment: .leading, spacing: 7) {
                Text(state.running
                     ? "JUNE is running in the menu bar. Stop turns off mic & camera."
                     : "JUNE keeps running in the menu bar after you start it.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(JColor.secondary)
                Text("No account  \u{00B7}  no cloud  \u{00B7}  nothing recorded")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(JColor.muted)
            }

            Spacer(minLength: 12)

            VStack(alignment: .trailing, spacing: 8) {
                if state.running {
                    Button("Stop JUNE") { onStop() }
                        .buttonStyle(PrimaryButtonStyle(active: true, accentTint: true))
                } else {
                    Button("Start JUNE") { onStart() }
                        .buttonStyle(PrimaryButtonStyle(active: state.canStart))
                }

                if state.running {
                    Text("Sensors active \u{00B7} tap Stop when stepping away")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(JColor.accent)
                } else if !state.canStart {
                    Text("Needs \(state.missing.joined(separator: ", "))")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(JColor.secondary)
                } else if state.accessibility != .granted {
                    Text("Accessibility off \u{00B7} click & close limited")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(JColor.muted)
                }
            }
        }
    }

    // MARK: - Plumbing

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(JColor.secondary)
    }

    private enum Kind {
        case microphone, speech, accessibility, camera
    }

    private func status(_ kind: Kind) -> AppState.Permission {
        switch kind {
        case .microphone: return state.microphone
        case .speech: return state.speech
        case .accessibility: return state.accessibility
        case .camera: return state.camera
        }
    }

    private func request(_ kind: Kind) {
        switch kind {
        case .microphone: state.requestMicrophone()
        case .speech: state.requestSpeech()
        case .accessibility: state.requestAccessibility()
        case .camera: state.requestCamera()
        }
    }
}

// MARK: - Styles

struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(JColor.ink)
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background(JColor.paper)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(JColor.hairline, lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.65 : 1)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var active = true
    var accentTint = false

    func makeBody(configuration: Configuration) -> some View {
        let fill = accentTint ? JColor.accent : (active ? JColor.ink : JColor.ink.opacity(0.35))
        configuration.label
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(JColor.paper)
            .frame(width: 168, height: 44)
            .background(fill)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

// MARK: - Diagram

struct GazeDiagram: View {
    var body: some View {
        Canvas { context, size in
            let insetX: CGFloat = 10
            let insetY: CGFloat = 8
            let ringRect = CGRect(x: insetX, y: insetY,
                                  width: size.width - insetX * 2,
                                  height: size.height - insetY * 2)
            let ring = Path(roundedRect: ringRect, cornerRadius: 12)
            context.stroke(ring,
                           with: .color(JColor.accent.opacity(0.45)),
                           style: StrokeStyle(lineWidth: 1.2))

            let pts = [
                CGPoint(x: size.width / 2, y: size.height / 2),
                CGPoint(x: size.width / 2, y: insetY),
                CGPoint(x: size.width - insetX, y: size.height / 2),
                CGPoint(x: size.width / 2, y: size.height - insetY),
                CGPoint(x: insetX, y: size.height / 2)
            ]
            for (idx, pt) in pts.enumerated() {
                let r: CGFloat = idx == 1 ? 3.2 : 2.3
                let rect = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
                context.fill(Path(ellipseIn: rect),
                             with: .color(idx == 1 ? JColor.accent : JColor.secondary.opacity(0.5)))
            }
        }
        .accessibilityLabel("Eye-extent ring calibration")
    }
}

struct PointerSwatch: View {
    let style: GazePointerStyle
    let selected: Bool

    var body: some View {
        Canvas { ctx, size in
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            switch style {
            case .frostedHalo:
                let r = CGRect(x: c.x - 8, y: c.y - 8, width: 16, height: 16)
                ctx.fill(Path(ellipseIn: r), with: .color(.white.opacity(0.14)))
                ctx.stroke(Path(ellipseIn: r), with: .color(.white.opacity(0.55)), lineWidth: 1.2)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 2, y: c.y - 2, width: 4, height: 4)), with: .color(.white))
            case .dualContrast:
                let r = CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14)
                ctx.stroke(Path(ellipseIn: r), with: .color(.black.opacity(0.45)), lineWidth: 2.2)
                ctx.stroke(Path(ellipseIn: r), with: .color(.white), lineWidth: 1.1)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 1.8, y: c.y - 1.8, width: 3.6, height: 3.6)), with: .color(.white))
            case .terracottaPin:
                let col = Color(red: 0.85, green: 0.38, blue: 0.27)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 8, y: c.y - 8, width: 16, height: 16)), with: .color(col.opacity(0.24)))
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6)), with: .color(col))
            case .champagneGold:
                let col = Color(red: 0.84, green: 0.72, blue: 0.49)
                let r = CGRect(x: c.x - 7.5, y: c.y - 7.5, width: 15, height: 15)
                ctx.stroke(Path(ellipseIn: r), with: .color(col), lineWidth: 1.3)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 2, y: c.y - 2, width: 4, height: 4)), with: .color(col))
            case .cobaltLens:
                let col = Color(red: 0.30, green: 0.55, blue: 1.0)
                let r = CGRect(x: c.x - 8, y: c.y - 8, width: 16, height: 16)
                ctx.fill(Path(ellipseIn: r), with: .color(col.opacity(0.24)))
                ctx.stroke(Path(ellipseIn: r), with: .color(col.opacity(0.85)), lineWidth: 1.2)
            case .microTeardrop:
                var p = Path()
                p.move(to: CGPoint(x: c.x - 3, y: c.y - 5))
                p.addLine(to: CGPoint(x: c.x + 6, y: c.y))
                p.addLine(to: CGPoint(x: c.x + 1, y: c.y + 2))
                p.addLine(to: CGPoint(x: c.x - 1, y: c.y + 7))
                p.closeSubpath()
                ctx.fill(p, with: .color(.white))
            case .leicaVermilion:
                let col = Color(red: 0.90, green: 0.28, blue: 0.23)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 6, y: c.y - 6, width: 12, height: 12)), with: .color(col.opacity(0.22)))
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 2.8, y: c.y - 2.8, width: 5.6, height: 5.6)), with: .color(col))
            case .indigoOrb:
                let col = Color(red: 0.42, green: 0.42, blue: 0.90)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 9, y: c.y - 9, width: 18, height: 18)), with: .color(col.opacity(0.18)))
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 5.5, y: c.y - 5.5, width: 11, height: 11)), with: .color(col.opacity(0.38)))
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 2.5, y: c.y - 2.5, width: 5, height: 5)), with: .color(col))
            case .dwellArc:
                let r = CGRect(x: c.x - 7.5, y: c.y - 7.5, width: 15, height: 15)
                ctx.stroke(Path(ellipseIn: r), with: .color(.white.opacity(0.35)), lineWidth: 1.1)
                var arc = Path()
                arc.addArc(center: c, radius: 7.5, startAngle: .degrees(-90), endAngle: .degrees(140), clockwise: false)
                ctx.stroke(arc, with: .color(Color(red: 0.94, green: 0.62, blue: 0.35)), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 1.8, y: c.y - 1.8, width: 3.6, height: 3.6)), with: .color(.white))
            case .openBrackets:
                let arm: CGFloat = 3.5
                let r = CGRect(x: c.x - 6.5, y: c.y - 6.5, width: 13, height: 13)
                var p = Path()
                p.move(to: CGPoint(x: r.minX, y: r.minY + arm)); p.addLine(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.minX + arm, y: r.minY))
                p.move(to: CGPoint(x: r.maxX - arm, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY + arm))
                p.move(to: CGPoint(x: r.minX, y: r.maxY - arm)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX + arm, y: r.maxY))
                p.move(to: CGPoint(x: r.maxX - arm, y: r.maxY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - arm))
                ctx.stroke(p, with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
            }
        }
        .frame(width: 28, height: 28)
        .background(Color(red: 0.11, green: 0.12, blue: 0.15))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(selected ? Color(red: 0.23, green: 0.44, blue: 0.85) : JColor.hairline, lineWidth: selected ? 2 : 1)
        )
    }
}
