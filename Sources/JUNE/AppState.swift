import SwiftUI
import AVFoundation
import Speech
import AppKit

/// Everything the setup window shows, and the only place permissions are
/// requested. No polling of the microphone: status is read on demand.
final class AppState: ObservableObject {

    enum Permission: Equatable {
        case unknown, granted, denied
    }

    @Published var microphone: Permission = .unknown
    @Published var speech: Permission = .unknown
    @Published var accessibility: Permission = .unknown
    @Published var camera: Permission = .unknown

    @Published var calibrated = false
    @Published var calibrationPoints = 0
    @Published var calibrationError: Double = 0
    @Published var running = false
    @Published var busyCalibrating = false
    @Published var pointerStyle: GazePointerStyle = GazePointerStyle.stored {
        didSet {
            GazePointerStyle.stored = pointerStyle
            onPointerStyleChanged?(pointerStyle)
        }
    }

    var onPointerStyleChanged: ((GazePointerStyle) -> Void)?

    private var poll: Timer?
    private var accessibilityPrompted = false

    init() {
        // Calibration from an older schema was fitted with a different mapping;
        // drop it so the next run starts from a clean, trusted calibration.
        GazeModelStore.clearIfStale()
        calibrated = GazeModelStore.exists
        calibrationPoints = GazeModelStore.frameCount
        calibrationError = GazeModelStore.error
        refresh()
    }

    var canStart: Bool {
        microphone == .granted && speech == .granted && calibrated
    }

    var missing: [String] {
        var names: [String] = []
        if microphone != .granted { names.append("Microphone") }
        if speech != .granted { names.append("Speech") }
        if !calibrated { names.append("Calibration") }
        return names
    }

    func refresh() {
        microphone = Self.micStatus()
        speech = Self.speechStatus()
        camera = Self.cameraStatus()

        let now = AX.isTrustedLive() ? Permission.granted : .denied
        if accessibility != .granted && now == .granted {
            // They just flipped the switch in System Settings. Coming forward
            // once, right now, saves a trip to the menu bar — and this is the
            // only moment it means "you are done", not "you are busy".
            NSApp.activate(ignoringOtherApps: true)
            for window in NSApp.windows where window.isVisible {
                window.makeKeyAndOrderFront(nil)
            }
        }
        accessibility = now
    }

    func startPolling() {
        poll?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(timer, forMode: .common)
        poll = timer
    }

    func stopPolling() {
        poll?.invalidate()
        poll = nil
    }

    // MARK: - Requests

    func requestMicrophone() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            refresh()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                DispatchQueue.main.async {
                    self.refresh()
                    self.comeBack()
                }
            }
        default:
            SystemSettings.open("Privacy_Microphone")
        }
    }

    func requestSpeech() {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            refresh()
        case .notDetermined:
            SFSpeechRecognizer.requestAuthorization { _ in
                DispatchQueue.main.async {
                    self.refresh()
                    self.comeBack()
                }
            }
        default:
            SystemSettings.open("Privacy_SpeechRecognition")
        }
    }

    func requestAccessibility() {
        if AX.isTrustedLive() {
            accessibilityPrompted = false
            refresh()
        } else if !accessibilityPrompted {
            // First click: show only Apple's "Open System Settings / Deny"
            // prompt so both windows don't open at the same time.
            accessibilityPrompted = true
            _ = AX.isTrusted(prompt: true)
        } else {
            // If macOS suppressed a repeat prompt after Deny, take them
            // straight to the Accessibility pane so Allow always works.
            _ = AX.isTrusted(prompt: true)
            SystemSettings.open("Privacy_Accessibility")
        }
    }

    func requestCamera() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            refresh()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { _ in
                DispatchQueue.main.async {
                    self.refresh()
                    self.comeBack()
                }
            }
        default:
            SystemSettings.open("Privacy_Camera")
        }
    }

    /// After a system prompt is dismissed, the app is usually behind
    /// everything. Bring it back so the next row is one click away.
    private func comeBack() {
        NSApp.activate(ignoringOtherApps: true)
        for window in NSApp.windows where window.isVisible {
            window.makeKeyAndOrderFront(nil)
        }
    }

    func connect() {
        requestCamera()
    }

    // MARK: - Status readers

    private static func micStatus() -> Permission {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .unknown
        @unknown default: return .unknown
        }
    }

    private static func cameraStatus() -> Permission {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .unknown
        @unknown default: return .unknown
        }
    }

    private static func speechStatus() -> Permission {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .unknown
        @unknown default: return .unknown
        }
    }
}

enum SystemSettings {
    static func open(_ anchor: String) {
        let modern = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(anchor)"
        if let url = URL(string: modern) {
            NSWorkspace.shared.open(url)
        }
    }
}
