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
    let onCalibrate: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            hero.padding(.top, 30)
            permissions.padding(.top, 28)
            eyeTracking.padding(.top, 16)
            Spacer(minLength: 20)
            footer
        }
        .padding(.horizontal, 40)
        .padding(.top, 46)
        .padding(.bottom, 30)
        .frame(width: 760, height: 704)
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
        case .unknown:
            // macOS has not been asked yet: asking is the right verb.
            Button("Allow") { request(kind) }
                .buttonStyle(QuietButtonStyle())
        case .denied:
            // Already answered, or macOS has no prompt of its own. "Open" is
            // honest about what the click does, and it never claims to be
            // ungranted when it is.
            Button("Open") { request(kind) }
                .buttonStyle(QuietButtonStyle())
        }
    }

    // MARK: - Eye tracking

    private var eyeTracking: some View {
        HStack(spacing: 18) {
            GazeDiagram()
                .frame(width: 132, height: 52)

            VStack(alignment: .leading, spacing: 4) {
                Text("Eye tracking")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(JColor.ink)
                Text(state.calibrated
                     ? "Calibrated \u{00B7} \(state.calibrationPoints.formatted()) frames \u{00B7} \(Int((state.calibrationError * 100).rounded()))% error"
                     : "Two 15-second passes \u{00B7} head still, then moving")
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
        .padding(.vertical, 14)
        .background(JColor.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(JColor.hairline, lineWidth: 1)
        )
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(alignment: .bottom, spacing: 24) {
            VStack(alignment: .leading, spacing: 7) {
                Text("JUNE keeps running in the menu bar after you start it.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(JColor.secondary)
                Text("No account  \u{00B7}  no cloud  \u{00B7}  nothing recorded")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(JColor.muted)
            }

            Spacer(minLength: 12)

            VStack(alignment: .trailing, spacing: 8) {
                Button("Start JUNE") { onStart() }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(!state.canStart)

                if !state.canStart {
                    Text("Needs \(state.missing.joined(separator: ", "))")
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
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(JColor.paper)
            .frame(width: 168, height: 44)
            .background(isEnabled ? JColor.ink : JColor.ink.opacity(0.30))
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

// MARK: - Diagram

struct GazeDiagram: View {
    var body: some View {
        Canvas { context, size in
            let inset: CGFloat = 6
            let rows = 3
            var path = Path()
            var dots: [CGPoint] = []
            var previousEnd: CGPoint?

            for row in 0..<rows {
                let y = size.height * (0.24 + CGFloat(row) * 0.26)
                let left = CGPoint(x: inset, y: y)
                let right = CGPoint(x: size.width - inset, y: y)
                let start = row % 2 == 0 ? left : right
                let end = row % 2 == 0 ? right : left

                if let previousEnd {
                    path.move(to: previousEnd)
                    path.addLine(to: start)
                }
                path.move(to: start)
                path.addLine(to: end)

                dots.append(start)
                dots.append(end)
                previousEnd = end
            }

            context.stroke(path,
                           with: .color(JColor.accent.opacity(0.4)),
                           style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))

            for (index, point) in dots.enumerated() {
                let radius: CGFloat = (index == 0 || index == dots.count - 1) ? 2.6 : 1.6
                let rect = CGRect(x: point.x - radius, y: point.y - radius,
                                  width: radius * 2, height: radius * 2)
                context.fill(Path(ellipseIn: rect),
                             with: .color(index == dots.count - 1 ? JColor.accent : JColor.hairline))
            }
        }
        .accessibilityLabel("Calibration path")
    }
}
