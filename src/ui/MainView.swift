import SwiftUI

struct MainView: View {
    static let size = CGSize(width: 520, height: 620)

    let input: ScreenInput
    let meter: LevelMeter
    let act: @MainActor (ScreenAction) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let screen = Screen(input)
        let palette = Palette(scheme)
        VStack(spacing: 0) {
            Spheres(scene: screen.scene, meter: meter)
                .frame(width: 240, height: screen.choices.isEmpty ? 230 : 160)
                .padding(.top, 34).padding(.bottom, 8)
            VStack(spacing: 10) {
                Text(screen.title).id(screen.title).transition(.blurReplace).font(.system(size: 27, weight: .medium)).tracking(-0.6)
                    .foregroundStyle(palette.gray(1)).accessibilityAddTraits(.isHeader)
                    .lineLimit(2).minimumScaleFactor(0.7)
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    if screen.isProblem { Image(systemName: "exclamationmark.circle").accessibilityLabel("Problem") }
                    Text(screen.detail).lineSpacing(3)
                }
                .font(.system(size: 14))
                .foregroundStyle(screen.isProblem ? palette.problem : palette.gray(0.68))
                .fixedSize(horizontal: false, vertical: true)
                .id(screen.detail).transition(.blurReplace)
            }
            .multilineTextAlignment(.center)
            if !screen.choices.isEmpty { choiceList(screen.choices).padding(.top, 20) }
            if !screen.rows.isEmpty {
                VStack(spacing: 0) { ForEach(screen.rows, id: \.title) { StatusRow(row: $0, act: act) } }
                    .padding(.top, 18)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if !screen.readouts.isEmpty { readoutRow(screen.readouts).padding(.top, 14).transition(.opacity) }
            Spacer(minLength: 12)
            buttons(screen).frame(height: 44).padding(.top, 14).padding(.bottom, 32)
        }
        .padding(.horizontal, 44)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(palette.background)
        .animation(.spring(response: 0.55, dampingFraction: 0.88), value: screen)
    }

    private func buttons(_ screen: Screen) -> some View {
        HStack(spacing: 12) {
            if screen.isWorking { ProgressView().controlSize(.small).accessibilityLabel("Working") }
            if let button = screen.secondary {
                Button(button.title) { act(button.action) }.buttonStyle(PillStyle(prominent: false))
                    .keyboardShortcut(.cancelAction)
            }
            if let button = screen.primary {
                Button(button.title) { act(button.action) }.buttonStyle(PillStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func readoutRow(_ readouts: [Screen.Readout]) -> some View {
        let palette = Palette(scheme)
        return HStack(spacing: 0) {
            ForEach(readouts.indices, id: \.self) { index in
                VStack(spacing: 2) {
                    Text(readouts[index].value).font(.system(size: 17)).monospacedDigit()
                        .foregroundStyle(palette.gray(1)).contentTransition(.numericText())
                    Text(readouts[index].label).font(.system(size: 11, weight: .medium)).foregroundStyle(palette.gray(0.62))
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func choiceList(_ choices: [Screen.Choice]) -> some View {
        ScrollView {
            VStack(spacing: 8) {
                ForEach(choices.indices, id: \.self) { index in
                    Button { act(.use(index)) } label: {
                        HStack {
                            Text(choices[index].name).lineLimit(1)
                            Spacer()
                            Image(systemName: choices[index].isCurrent ? "checkmark" : "chevron.right").font(.system(size: 11))
                                .accessibilityLabel(choices[index].isCurrent ? "In use" : "")
                        }
                    }
                    .buttonStyle(PillStyle(prominent: false))
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: 150)
    }
}

/// One line that lights up when its part works.
private struct StatusRow: View {
    let row: Screen.Row
    let act: @MainActor (ScreenAction) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = Palette(scheme)
        HStack(spacing: 14) {
            Image(systemName: row.symbol).font(.system(size: 15)).frame(width: 24)
                .foregroundStyle(palette.gray(row.isOn ? 1 : 0.55)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title).font(.system(size: 14, weight: .medium)).foregroundStyle(palette.gray(1))
                Text(row.detail).font(.system(size: 12.5)).foregroundStyle(palette.gray(0.68)).contentTransition(.opacity)
            }
            Spacer(minLength: 8)
            if let button = row.button {
                Button(button.title) { act(button.action) }.buttonStyle(PillStyle(prominent: false))
            } else {
                Circle().fill(palette.gray(row.isOn ? 1 : 0.2)).frame(width: 8, height: 8).padding(.trailing, 6)
                    .accessibilityLabel(row.isOn ? "On" : "Off")
            }
        }
        .frame(height: 58)
        .overlay(alignment: .top) { Rectangle().fill(palette.gray(0.12)).frame(height: 1) }
        .accessibilityElement(children: .contain)
    }
}

/// The pill from Kinesis, without its color.
private struct PillStyle: ButtonStyle {
    let prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        Pill(prominent: prominent, configuration: configuration)
    }

    private struct Pill: View {
        let prominent: Bool
        let configuration: Configuration
        @State private var hovered = false
        @Environment(\.colorScheme) private var scheme
    
        var body: some View {
            let palette = Palette(scheme)
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 20).padding(.vertical, 11)
                .foregroundStyle(palette.gray(prominent ? 0 : 1))
                .background(Capsule().fill(palette.gray(prominent ? (hovered ? 0.85 : 1) : (hovered ? 0.16 : 0.09))))
                .contentShape(Capsule())
                .opacity(configuration.isPressed ? 0.8 : 1)
                .scaleEffect(configuration.isPressed ? 0.975 : 1)
                .animation(.spring(response: 0.22, dampingFraction: 0.86), value: configuration.isPressed)
                .onHover { hovered = $0 }
        }
    }
}
