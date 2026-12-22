/// Time since Start, which the stream stamps its entries with.
@MainActor
final class Stopwatch {
    private let now: () -> Double
    private var startedAt: Double

    /// `now` is seconds on any clock that only goes forward.
    init(now: @escaping () -> Double) {
        self.now = now
        startedAt = now()
    }

    func restart() { startedAt = now() }
    var elapsed: Double { now() - startedAt }
    /// "12.34s"
    var stamp: StreamValue { .raw("\(fixed(elapsed, 2))s") }
}
