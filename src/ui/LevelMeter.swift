import Foundation

/// The loudness of the PC's audio, from 0 to 1. It is separate from the rest of the
/// state, so 30 updates a second redraw only the spheres.
@MainActor
final class LevelMeter: ObservableObject {
    @Published private(set) var level = 0.0
    private var timer: Timer?

    /// Calls `read` 30 times a second until `stop`, and reports each peak to `onPeak`.
    func start(read: @escaping @MainActor () -> Double, onPeak: @escaping @MainActor (Double) -> Void) {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            // The main run loop owns this timer, so this is always the main thread.
            MainActor.assumeIsolated {
                guard let self else { return }
                let peak = min(1, max(0, read()))
                onPeak(peak)
                // Rise at once and fall slowly. Skip changes too small to see.
                let next = max(peak, self.level * 0.85)
                let shown = next < 0.005 ? 0 : next
                if shown != self.level { self.level = shown }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        level = 0
    }
}
