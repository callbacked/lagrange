import SwiftUI

/// Black, white, and gray. Red appears only for a problem.
struct Palette {
    let ink: Double
    let ground: Double

    init(_ scheme: ColorScheme) {
        (ink, ground) = scheme == .dark ? (0.96, 0.09) : (0.05, 0.93)
    }

    /// 1 is ink and 0 is the background.
    func gray(_ amount: Double) -> Color { Color(white: ground + (ink - ground) * amount) }
    var background: LinearGradient {
        LinearGradient(colors: [Color(white: ground + 0.045), Color(white: ground - 0.045)], startPoint: .top, endPoint: .bottom)
    }
    var problem: Color { ink > 0.5 ? Color(red: 1, green: 0.5, blue: 0.45) : Color(red: 0.75, green: 0.16, blue: 0.13) }
}

/// The logo, alive. The large sphere is the PC and the small one is the Mac. They
/// drift together as the two connect, and the point between them is the sound.
/// They always move: the motion is what this window has to say.
struct Spheres: View {
    let scene: Screen.Scene
    @ObservedObject var meter: LevelMeter
    @Environment(\.colorScheme) private var scheme

    /// Positions along the tilted axis, in the icon's 100-point square.
    private var pcX: Double { scene == .apart ? 24 : scene == .approaching ? 29 : 33 }
    private var macX: Double { scene == .apart ? 91 : scene == .approaching ? 84 : 79 }
    private var joined: Bool { scene == .together || scene == .controlling }

    var body: some View {
        // While it connects, the pair sways as if each one feels the other.
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: scene != .approaching)) { timeline in
            let sway = scene == .approaching ? sin(timeline.date.timeIntervalSinceReferenceDate * 2.4) : 0
            spheres(sway: sway)
        }
        .animation(.spring(response: 1.1, dampingFraction: 0.8), value: scene)
        .accessibilityHidden(true)
    }

    private func spheres(sway: Double) -> some View {
        GeometryReader { geometry in
            let unit = min(geometry.size.width, geometry.size.height) / 100
            ZStack {
                sphere(diameter: 37 * unit).offset(x: (pcX - 50 + sway * 1.2) * unit)
                sphere(diameter: 17 * unit).offset(x: (macX - 50 - sway * 2.6) * unit)
                Circle().fill(Palette(scheme).gray(1))
                    .frame(width: 8.4 * unit, height: 8.4 * unit)
                    .scaleEffect(joined ? 1 + meter.level * 0.7 : 0.01)
                    .opacity(joined ? 1 : 0)
                    .offset(x: 11 * unit)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .rotationEffect(.degrees(-35))
            .opacity(scene == .apart ? 0.45 : 1)
        }
    }

    private func sphere(diameter: Double) -> some View {
        let palette = Palette(scheme)
        let light = Gradient(stops: [.init(color: palette.gray(1), location: 0), .init(color: palette.gray(0.84), location: 0.45),
                                     .init(color: palette.gray(0.25), location: 1)])
        // The spheres open up while you control the PC, like the menu bar icon.
        return Ring(hole: scene == .controlling ? 0.5 : 0)
            .fill(RadialGradient(gradient: light, center: UnitPoint(x: 0.36, y: 0.3), startRadius: 0, endRadius: diameter * 0.8),
                  style: FillStyle(eoFill: true))
            .frame(width: diameter, height: diameter)
    }
}

/// A disc with a round hole. The hole's size is a share of the disc's.
private struct Ring: Shape {
    var hole: Double
    var animatableData: Double {
        get { hole }
        set { hole = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path(ellipseIn: rect)
        if hole > 0 {
            path.addEllipse(in: rect.insetBy(dx: rect.width * (1 - hole) / 2, dy: rect.height * (1 - hole) / 2))
        }
        return path
    }
}
