// Checks the window's screens, and draws each one in light and dark.
// Usage: screen-test OUTPUT_FOLDER
import AppKit
import SwiftUI

@main
@MainActor
struct ScreenTest {
    static var failures = 0

    static func check(_ ok: Bool, _ what: String) {
        if !ok { print("FAIL  \(what)"); failures += 1 }
    }

    static func input(_ connection: ScreenInput.Connection? = nil, _ change: (inout ScreenInput) -> Void = { _ in }) -> ScreenInput {
        var input = ScreenInput(foundPCs: ["GAMING-PC"], chosenPC: connection == nil ? nil : "GAMING-PC")
        input.connection = connection ?? .connecting
        change(&input)
        return input
    }

    static let launchError = "Sunshine refused /launch: Failed to initialize video capture/encoding. Is a display connected and turned on? (503)"
    static let states: [(String, ScreenInput)] = [
        ("found", input()),
        ("found-many", input { $0.foundPCs = ["GAMING-PC", "LIVING-ROOM", "A-VERY-LONG-COMPUTER-NAME-FOR-A-SMALL-ROW-1234", "FOURTH"] }),
        ("not-paired", input { $0.foundPCs = [] }),
        ("no-moonlight", input { $0.foundPCs = []; $0.moonlightInstalled = false }),
        ("moonlight-open", input(.connecting) { $0.moonlightOpen = true }),
        ("connecting", input(.connecting)),
        ("unreachable", input(.failed(.unreachable))),
        ("pairing-refused", input(.failed(.pairing))),
        ("keychain", input(.failed(.keychain("User interaction is not allowed.")))),
        ("stream-error", input(.failed(.other(launchError, retrying: true)))),
        ("connected", input(.connected)),
        ("heard", input(.connected) { $0.heardAudio = true }),
        ("access", input(.connected) { $0.heardAudio = true; $0.accessAllowed = true }),
        ("controlling", input(.connected) { $0.heardAudio = true; $0.accessAllowed = true; $0.controlsPC = true }),
        ("status", input(.connected) {
            $0.isSetUp = true; $0.heardAudio = true; $0.accessAllowed = true
            $0.route = "Over your local network"; $0.stats = .init(network: 4, buffer: 12)
        }),
        ("status-many", input(.connected) {
            $0.isSetUp = true; $0.foundPCs = ["GAMING-PC", "LIVING-ROOM"]; $0.currentPC = 0
            $0.route = "Over your saved address"; $0.stats = .init(network: nil, buffer: 80)
        }),
        ("switch", input { $0.isSetUp = true; $0.foundPCs = ["GAMING-PC", "LIVING-ROOM"]; $0.currentPC = 0 }),
        ("off", input(.off) { $0.isSetUp = true }),
        ("moonlight-playing", input(.off) { $0.isSetUp = true; $0.moonlightOpen = true }),
        ("moonlight-quitting", input(.off) { $0.isSetUp = true; $0.moonlightOpen = true; $0.quittingMoonlight = true }),
        ("long-name", input(.connected) { $0.chosenPC = "A-VERY-LONG-COMPUTER-NAME-FOR-A-SMALL-ROW-1234" }),
    ]

    static func main() throws {
        for (name, input) in states {
            let screen = Screen(input)
            check(!screen.title.isEmpty && !screen.detail.isEmpty, "\(name) explains itself")
            check(screen.primary != nil || screen.secondary != nil || !screen.choices.isEmpty, "\(name) has a way out")
        }
        check(Screen(input()).primary?.action == .use(0), "one PC takes one click")
        check(Screen(input(.failed(.unreachable)) { $0.heardAudio = true }).isProblem, "a drop after connecting shows")
        check(Screen(input(.failed(.other("x", retrying: false)))).primary?.action == .retry, "a stopped session offers a retry")
        check(Screen(input(.connected)).rows.map(\.isOn) == [false, false], "nothing lights up before it works")
        check(Screen(input(.connected)).rows[1].button?.action == .allowAccess, "missing access has a button")

        let many = input(.failed(.unreachable)) { $0.isSetUp = true; $0.foundPCs = ["A", "B"] }
        check(Screen(many).secondary?.action == .switchPC, "a PC that is off lets you switch")
        check(Screen(input { $0.isSetUp = true; $0.foundPCs = ["A", "B"]; $0.currentPC = 1 }).choices.map(\.isCurrent) == [false, true],
              "the list marks the PC in use")

        let folder = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = NSApplication.shared
        for (mode, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for (name, input) in states {
                let view = NSHostingView(rootView: MainView(input: input, meter: LevelMeter(), act: { _ in }))
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: MainView.size), styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: appearance)
                window.contentView = view
                view.layoutSubtreeIfNeeded()
                check(view.fittingSize.height <= MainView.size.height, "\(name) fits")
                guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { check(false, "\(name) draws"); continue }
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(name)-\(mode).png"))
            }
        }
        print("\(states.count) screens, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
