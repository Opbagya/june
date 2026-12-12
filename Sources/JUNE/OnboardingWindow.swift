import AppKit
import SwiftUI

final class OnboardingWindowController: NSWindowController {

    init(state: AppState,
         onStart: @escaping () -> Void,
         onStop: @escaping () -> Void,
         onCalibrate: @escaping () -> Void) {
        let root = OnboardingView(state: state, onStart: onStart, onStop: onStop, onCalibrate: onCalibrate)
        let hosting = NSHostingController(rootView: root)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 704),
                              styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                              backing: .buffered,
                              defer: false)
        window.title = "JUNE"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.backgroundColor = NSColor(srgbRed: 0.965, green: 0.957, blue: 0.937, alpha: 1)
        window.appearance = NSAppearance(named: .aqua)
        window.contentViewController = hosting
        window.setContentSize(NSSize(width: 760, height: 704))
        window.minSize = NSSize(width: 760, height: 704)
        window.isReleasedWhenClosed = false
        // A menu-bar-only app normally hides its windows the moment it loses
        // focus — which meant the setup window vanished behind every system
        // permission prompt. Keep it on screen instead.
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.center()

        super.init(window: window)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show() {
        guard let window else { return }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
