import AppKit
import ApplicationServices
import SwiftUI

@MainActor
@objc protocol MainWindowDelegate {
    /// The PC that worked last, or nil before the first setup.
    var savedPairing: Pairing? { get }
    func mainWindowDidChoose(_ pairing: Pairing)
    func mainWindowDidCancel()
}

/// Connects the screens to the session. The app delegate decides what a choice means.
@MainActor
@objc(MainWindow)
final class MainWindow: NSObject, NSWindowDelegate {
    private static let moonlightID = "com.moonlight-stream.Moonlight"

    private final class Model: ObservableObject {
        @Published var input = ScreenInput()
    }

    private struct Root: View {
        @ObservedObject var model: Model
        let meter: LevelMeter
        let act: @MainActor (ScreenAction) -> Void
        var body: some View { MainView(input: model.input, meter: meter, act: act) }
    }

    private let session: Session
    private weak var delegate: (any MainWindowDelegate)?
    private let model = Model()
    private let meter = LevelMeter()
    private var window: NSWindow?
    private var found: [Pairing] = []
    private var chosen: Pairing?
    private var saveProblem: String?
    /// The first connection says where Lagrange lives. After that, the window shows the route.
    private var isFirstTime = false

    @objc init(session: Session, delegate: any MainWindowDelegate) {
        self.session = session
        self.delegate = delegate
    }

    /// Shows the status of the PC in use, or setup if there is none.
    @objc func show() {
        if window == nil {
            isFirstTime = delegate?.savedPairing == nil
            model.input = ScreenInput()
            findPCs()
            follow(session.pairing)
            window = makeWindow()
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    /// Shows another PC, after a switch in the menu.
    @objc func follow(_ pairing: Pairing?) {
        chosen = pairing
        saveProblem = nil
        meter.stop()
        model.input.heardAudio = false
        model.input.stats = nil
        model.input.chosenPC = pairing?.name
        model.input.connection = connection
        model.input.isSetUp = isSetUp
    }

    @objc func showSaveProblem(_ reason: String) {
        saveProblem = reason
    }

    /// The app calls this every second and after each session change.
    @objc func refresh(moonlightOpen: Bool) {
        guard window != nil else { return }
        var next = model.input
        next.moonlightOpen = moonlightOpen
        next.connection = connection
        next.isSetUp = isSetUp
        next.accessAllowed = AXIsProcessTrusted()
        next.controlsPC = inputGetStats().controlsPC
        if chosen != nil, next.connection == .connected {
            let audio = audioGetStats()
            let delay = session.networkDelayMs
            next.stats = .init(network: delay > 0 ? delay : nil, buffer: Int(audio.bufferMs.rounded()))
            next.route = isFirstTime ? nil : session.route.map { "Over your \($0)" }
            startMeter()
        } else {
            next.stats = nil
            meter.stop()
        }
        // Publish only real changes, so an idle window does no drawing.
        if next != model.input { model.input = next }
    }

    private var isSetUp: Bool {
        guard let saved = delegate?.savedPairing else { return false }
        return chosen == nil || chosen === saved
    }

    private var connection: ScreenInput.Connection {
        if let saveProblem { return .failed(.keychain(saveProblem)) }
        // The old session can still be closing. It says nothing about the new choice.
        guard let chosen, session.pairing === chosen else { return .connecting }
        if session.state == .connected { return .connected }
        guard let message = session.message else { return session.isActive ? .connecting : .off }
        switch session.problem {
        case .unreachable: return .failed(.unreachable)
        case .pairing: return .failed(.pairing)
        default: return .failed(.other(message, retrying: session.state == .retrying))
        }
    }

    private func findPCs() {
        let current = session.pairing
        found = Pairing.moonlightPairings()
        // Our copy still works after Moonlight forgets the PC.
        if let current, !found.contains(where: current.isSamePC) { found.insert(current, at: 0) }
        var next = model.input
        next.foundPCs = found.map(\.name)
        next.currentPC = current.flatMap { found.firstIndex(where: $0.isSamePC) }
        next.moonlightInstalled = moonlightURL != nil
        if next != model.input { model.input = next }
    }

    private func startMeter() {
        meter.start(read: { Double(audioGetStats().peak) }, onPeak: { [weak self] peak in
            guard let self, peak > 0.01, !self.model.input.heardAudio else { return }
            self.model.input.heardAudio = true
        })
    }

    private func choose(_ pairing: Pairing) {
        follow(pairing)
        model.input.connection = .connecting
        delegate?.mainWindowDidChoose(pairing)
    }

    private func cancel() {
        let saved = delegate?.savedPairing
        // Leaving the list changes nothing. Leaving a new PC goes back to the saved one.
        if chosen != nil { delegate?.mainWindowDidCancel() }
        follow(saved)
    }

    private func act(_ action: ScreenAction) {
        switch action {
        case .use(let index):
            guard found.indices.contains(index) else { return }
            // Picking the PC in use only leaves the list.
            if index == model.input.currentPC, model.input.isSetUp { cancel() } else { choose(found[index]) }
        case .cancel: cancel()
        case .switchPC:
            findPCs()
            follow(nil)
        case .retry:
            if let chosen { choose(chosen) }
        case .checkAgain: findPCs()
        case .close: window?.close()
        case .openMoonlight:
            if let moonlightURL { NSWorkspace.shared.openApplication(at: moonlightURL, configuration: .init()) }
        case .quitMoonlight:
            guard !model.input.quittingMoonlight else { return }
            model.input.quittingMoonlight = true
            Task {
                await quitApp(bundleID: Self.moonlightID)
                model.input.quittingMoonlight = false
            }
        case .getMoonlight:
            if let site = URL(string: "https://moonlight-stream.org") { NSWorkspace.shared.open(site) }
        case .allowAccess:
            // Without the permission, this shows the macOS request.
            _ = inputStart()
        }
    }

    private var moonlightURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.moonlightID) }

    private func makeWindow() -> NSWindow {
        let root = Root(model: model, meter: meter, act: { [weak self] in self?.act($0) })
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: MainView.size),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Lagrange"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        let content = NSHostingView(rootView: root.ignoresSafeArea())
        content.sizingOptions = []
        window.contentView = content
        window.setContentSize(MainView.size)
        window.center()
        return window
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // The user may have just paired in Moonlight.
        findPCs()
        guard let chosen, model.input.connection == .failed(.pairing) else { return }
        if let fresh = found.first(where: { $0.name == chosen.name }), !fresh.isEqual(chosen) { choose(fresh) }
    }

    func windowWillClose(_ notification: Notification) {
        meter.stop()
        window = nil
    }
}
