#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// Time spent in one stage of a render. Stages nest (e.g. downscaling inside drawing
/// images); each stage counts only its own time, without the stages inside it, so the
/// stages add up to the whole render.
public struct RenderTiming: Equatable, Sendable {
    public let stage: String
    public let milliseconds: Double
}

/// Collects `RenderTiming`s for the render running in the current task (see `timed`).
final class StageTimer: @unchecked Sendable {
    /// The timer of the render running in the current task, nil outside a render.
    @TaskLocal static var current: StageTimer?

    private let clock = ContinuousClock()
    private let lock = NSLock()
    private var totals: [String: Duration] = [:]
    private var order: [String] = []
    /// Time of the stages running inside each open stage, to subtract from it.
    private var nested: [Duration] = []

    var timings: [RenderTiming] {
        lock.lock()
        defer { lock.unlock() }
        return order.map { stage in
            let duration = totals[stage] ?? .zero
            let milliseconds = Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
            return RenderTiming(stage: stage, milliseconds: (milliseconds * 10).rounded() / 10)
        }
    }

    func measure<T>(_ stage: String, _ body: () throws -> T) rethrows -> T {
        lock.lock()
        nested.append(.zero)
        lock.unlock()
        let start = clock.now
        defer {
            let elapsed = clock.now - start
            lock.lock()
            let inner = nested.removeLast()
            if totals[stage] == nil { order.append(stage) }
            totals[stage, default: .zero] += elapsed - inner
            if !nested.isEmpty { nested[nested.count - 1] += elapsed }
            lock.unlock()
        }
        return try body()
    }

    var now: ContinuousClock.Instant { clock.now }

    /// Adds the time since `start` to `stage` (for work that awaits, which `measure` can't wrap).
    func record(_ stage: String, since start: ContinuousClock.Instant) {
        let elapsed = clock.now - start
        lock.lock()
        defer { lock.unlock() }
        if totals[stage] == nil { order.append(stage) }
        totals[stage, default: .zero] += elapsed
    }
}

/// Runs `body` as `stage` of the current render's timings (just runs it outside a render).
func timed<T>(_ stage: String, _ body: () throws -> T) rethrows -> T {
    guard let timer = StageTimer.current else { return try body() }
    return try timer.measure(stage, body)
}
