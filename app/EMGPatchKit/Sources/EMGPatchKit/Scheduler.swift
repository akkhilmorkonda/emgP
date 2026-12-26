import Foundation

/// A pending call that can be cancelled.
public final class ScheduledTask {
    private(set) var isCancelled = false
    public init() {}
    public func cancel() { isCancelled = true }
}

/// Time and delayed calls, injected so that tests can run on virtual time.
public protocol PatchScheduler: AnyObject {
    /// Seconds on a monotonic clock.
    var now: TimeInterval { get }
    @discardableResult
    func schedule(after delay: TimeInterval, _ action: @escaping () -> Void) -> ScheduledTask
}

/// Runs delayed calls on a serial queue, the one the session and transport live on.
public final class QueueScheduler: PatchScheduler {
    private let queue: DispatchQueue

    public init(queue: DispatchQueue) { self.queue = queue }

    public var now: TimeInterval { TimeInterval(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    @discardableResult
    public func schedule(after delay: TimeInterval, _ action: @escaping () -> Void) -> ScheduledTask {
        let task = ScheduledTask()
        queue.asyncAfter(deadline: .now() + delay) {
            if !task.isCancelled { action() }
        }
        return task
    }
}

/// Virtual time: nothing runs until `advance(by:)`.
public final class ManualScheduler: PatchScheduler {
    private struct Item {
        let time: TimeInterval
        let order: Int
        let task: ScheduledTask
        let action: () -> Void
    }

    public private(set) var now: TimeInterval = 0
    private var items: [Item] = []
    private var order = 0

    public init() {}

    @discardableResult
    public func schedule(after delay: TimeInterval, _ action: @escaping () -> Void) -> ScheduledTask {
        let task = ScheduledTask()
        order += 1
        items.append(Item(time: now + max(0, delay), order: order, task: task, action: action))
        return task
    }

    /// Runs everything due within the next `interval` seconds, in time order.
    public func advance(by interval: TimeInterval) {
        let end = now + interval
        while let index = items.indices.min(by: {
            (items[$0].time, items[$0].order) < (items[$1].time, items[$1].order)
        }), items[index].time <= end + 1e-9 {
            let item = items.remove(at: index)
            now = max(now, item.time)
            if !item.task.isCancelled { item.action() }
        }
        now = end
    }
}
