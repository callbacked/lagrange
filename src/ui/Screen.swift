/// What the window knows about the world, as plain values.
struct ScreenInput: Equatable, Sendable {
    enum Connection: Equatable, Sendable {
        case off, connecting, connected
        case failed(Problem)
    }
    enum Problem: Equatable, Sendable {
        case unreachable
        case pairing
        case keychain(String)
        case other(String, retrying: Bool)
    }
    struct Stats: Equatable, Sendable {
        var network: Int?  // Milliseconds, there and back.
        var buffer: Int    // Milliseconds of sound held in reserve.
    }

    var foundPCs: [String] = []
    /// The PC in use, if it is in the list.
    var currentPC: Int?
    /// Nil while the user picks a PC.
    var chosenPC: String?
    /// The chosen PC has worked before, so this is a status window and not setup.
    var isSetUp = false
    var moonlightInstalled = true
    var moonlightOpen = false
    var quittingMoonlight = false
    var connection = Connection.connecting
    var route: String?
    var stats: Stats?
    var heardAudio = false
    var accessAllowed = false
    var controlsPC = false
}

enum ScreenAction: Equatable, Sendable {
    case use(Int), cancel, retry, switchPC, close
    case checkAgain, openMoonlight, quitMoonlight, getMoonlight
    case allowAccess
}

/// What the window shows. The same input always gives the same screen, so every
/// state can be drawn and checked without a PC.
struct Screen: Equatable, Sendable {
    struct Button: Equatable, Sendable {
        let title: String
        let action: ScreenAction
    }
    struct Choice: Equatable, Sendable {
        let name: String
        let isCurrent: Bool
    }
    /// One thing that Lagrange does. It lights up when it works.
    struct Row: Equatable, Sendable {
        let symbol: String
        let title: String
        let detail: String
        let isOn: Bool
        var button: Button?
    }
    struct Readout: Equatable, Sendable {
        let value: String
        let label: String
    }
    enum Scene: Equatable, Sendable { case apart, approaching, together, controlling }

    let scene: Scene
    let title: String
    let detail: String
    var primary: Button?
    var secondary: Button?
    /// PCs to choose from. Empty when there is nothing to choose.
    var choices: [Choice] = []
    /// What works so far, once the PC is connected.
    var rows: [Row] = []
    var readouts: [Readout] = []
    var isProblem = false
    var isWorking = false

    init(_ input: ScreenInput) {
        guard let pc = input.chosenPC else {
            self = Self.choosing(input)
            return
        }
        // Moonlight plays the same sound, so Lagrange waits while it is open.
        if input.moonlightOpen {
            self = Self.waitingForMoonlight(input)
            return
        }
        switch input.connection {
        case .off:
            self = Self(.apart, "Not listening", "\(pc) is ready when you are.",
                        primary: Button(title: "Listen", action: .retry), secondary: Self.wayOut(input))
        case .connecting:
            self = Self(.approaching, "Connecting to \(pc)", "This takes a few seconds.", secondary: Self.wayOut(input), isWorking: true)
        case .connected:
            self = Self.connected(to: pc, input)
        case .failed(let problem):
            self = Self.failed(problem, pc, input)
        }
    }

    private init(_ scene: Scene, _ title: String, _ detail: String, primary: Button? = nil, secondary: Button? = nil,
                 choices: [Choice] = [], rows: [Row] = [], readouts: [Readout] = [], isProblem: Bool = false, isWorking: Bool = false) {
        self.scene = scene
        self.title = title
        self.detail = detail
        self.primary = primary
        self.secondary = secondary
        self.choices = choices
        self.rows = rows
        self.readouts = readouts
        self.isProblem = isProblem
        self.isWorking = isWorking
    }

    /// Setup can be canceled. A PC that is already set up can be switched, if there are others.
    private static func wayOut(_ input: ScreenInput) -> Button {
        if !input.isSetUp { return Button(title: "Cancel", action: .cancel) }
        return switchPC(input) ?? Button(title: "Close", action: .close)
    }

    private static func switchPC(_ input: ScreenInput) -> Button? {
        input.foundPCs.count > 1 ? Button(title: "Switch PC", action: .switchPC) : nil
    }

    private static func choosing(_ input: ScreenInput) -> Self {
        let copyNote = "Already paired with Moonlight, so you don’t need a PIN. Lagrange keeps a copy of the pairing in your keychain."
        let choices = input.foundPCs.enumerated().map { Choice(name: $1, isCurrent: $0 == input.currentPC) }
        if input.isSetUp {
            return Self(.apart, "Switch PC", "These are the PCs you paired with Moonlight.",
                        secondary: Button(title: "Back", action: .cancel), choices: choices)
        }
        switch choices.count {
        case 0 where input.moonlightInstalled:
            return Self(.apart, "Pair your PC in Moonlight", "Lagrange uses the pairing you make there. Come back when you’re done.",
                        primary: Button(title: "Open Moonlight", action: .openMoonlight),
                        secondary: Button(title: "Check Again", action: .checkAgain))
        case 0:
            return Self(.apart, "Start with Moonlight", "Install Moonlight and pair your PC. Lagrange picks up the pairing from there.",
                        primary: Button(title: "Get Moonlight", action: .getMoonlight),
                        secondary: Button(title: "Check Again", action: .checkAgain))
        case 1:
            return Self(.apart, "Found \(choices[0].name)", copyNote, primary: Button(title: "Use This PC", action: .use(0)))
        default:
            return Self(.apart, "Choose your PC", copyNote, choices: choices)
        }
    }

    private static func waitingForMoonlight(_ input: ScreenInput) -> Self {
        if input.quittingMoonlight {
            return Self(.approaching, "Quitting Moonlight", "This takes a few seconds.",
                        secondary: Button(title: "Close", action: .close), isWorking: true)
        }
        let quit = Button(title: "Quit Moonlight", action: .quitMoonlight)
        return input.isSetUp
            ? Self(.approaching, "Moonlight has the sound", "Lagrange takes over when you quit Moonlight.",
                   primary: quit, secondary: Button(title: "Close", action: .close))
            : Self(.approaching, "Quit Moonlight to continue", "Only one of them can play your PC’s sound at a time. Quitting ends any open stream.",
                   primary: quit, secondary: wayOut(input))
    }

    private static func failed(_ problem: ScreenInput.Problem, _ pc: String, _ input: ScreenInput) -> Self {
        let retry = Button(title: "Try Again", action: .retry)
        switch problem {
        case .unreachable:
            return Self(.apart, "Can’t reach \(pc)", "Check that it’s awake and that Sunshine is running. Lagrange keeps trying.",
                        secondary: wayOut(input), isProblem: true, isWorking: true)
        case .pairing:
            return Self(.apart, "\(pc) needs a new pairing", "Sunshine no longer accepts this one. Pair again in Moonlight, then come back.",
                        primary: Button(title: "Open Moonlight", action: .openMoonlight), secondary: wayOut(input), isProblem: true)
        case .keychain(let reason):
            return Self(.apart, "Couldn’t save the pairing", reason, primary: retry, secondary: wayOut(input), isProblem: true)
        case .other(let reason, let retrying):
            return Self(.apart, "Couldn’t play from \(pc)", reason, primary: retrying ? nil : retry, secondary: wayOut(input),
                        isProblem: true, isWorking: retrying)
        }
    }

    private static func connected(to pc: String, _ input: ScreenInput) -> Self {
        let sound = Row(symbol: "speaker.wave.2", title: "Sound",
                        detail: input.heardAudio ? "Playing on this Mac" : "Play something on your PC", isOn: input.heardAudio)
        let keys = Row(symbol: "keyboard", title: "Keyboard and mouse",
                       detail: input.controlsPC ? "On your PC. Press ⌥` to come back"
                           : input.accessAllowed ? "Press ⌥` to use them on your PC" : "Needs Accessibility access",
                       isOn: input.controlsPC, button: input.accessAllowed ? nil : Button(title: "Allow", action: .allowAccess))
        let readouts = input.stats.map { stats in
            [Readout(value: stats.network.map { "\($0) ms" } ?? "–", label: "Network delay"),
             Readout(value: "\(stats.buffer) ms", label: "Sound buffer")]
        }
        return Self(input.controlsPC ? .controlling : .together, input.controlsPC ? "You’re on \(pc)" : "Connected to \(pc)",
                    input.route ?? "Lagrange lives in your menu bar.", primary: Button(title: "Done", action: .close),
                    secondary: switchPC(input), rows: [sound, keys], readouts: readouts ?? [])
    }
}
