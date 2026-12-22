// A lock-free single-producer, single-consumer queue: the scheduler pushes, the render thread pops.
import Synchronization

final class EventQueue<Element: BitwiseCopyable>: @unchecked Sendable {
    private let capacity: Int
    private let buffer: UnsafeMutablePointer<Element>
    private let head = Atomic<Int>(0) // next to read; only the consumer moves it
    private let tail = Atomic<Int>(0) // next to write; only the producer moves it

    init(capacity: Int) {
        self.capacity = capacity
        buffer = .allocate(capacity: capacity)
    }

    deinit { buffer.deallocate() }

    /// Producer side. False when full (the event is dropped).
    @discardableResult
    func push(_ value: Element) -> Bool {
        let t = tail.load(ordering: .relaxed)
        let next = (t + 1) % capacity
        if next == head.load(ordering: .acquiring) { return false }
        buffer[t] = value
        tail.store(next, ordering: .releasing)
        return true
    }

    /// Consumer side.
    func pop() -> Element? {
        let h = head.load(ordering: .relaxed)
        if h == tail.load(ordering: .acquiring) { return nil }
        let value = buffer[h]
        head.store((h + 1) % capacity, ordering: .releasing)
        return value
    }
}
