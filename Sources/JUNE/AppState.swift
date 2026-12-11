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

    private var poll: Timer?

    init() {
        calibrated = GazeModelStore.exists
        calibrationPoints = GazeModelStore.frameCount
        calibrationError = GazeModelStore.error
        refresh()
    }

    var canStart: Bool {
        microphone == .granted && speech == .granted && accessibility == .granted
    }

    var missing: [String] {
        var names: [String] = []
        if microphone != .granted { names.append("Microphone") }
        if speech != .granted { names.append("Speech") }
        if accessibility != .granted { names.append("Accessibility") }
        return names
    }

    func refresh() {
        microphone = Self.micStatus()
        speech = Self.speechStatus()
        accessibility = AX.isTrusted() ? .granted : .denied
        camera = Self.cameraStatus()
    }

    func startPolling() {
        poll?.invalidate()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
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
                DispatchQueue.main.async { self.refresh() }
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
                DispatchQueue.main.async { self.refresh() }
            }
        default:
            SystemSettings.open("Privacy_SpeechRecognition")
        }
    }

    func requestAccessibility() {
        if AX.isTrusted() {
            refresh()
        } else {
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
                DispatchQueue.main.async { self.refresh() }
            }
        default:
            SystemSettings.open("Privacy_Camera")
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
