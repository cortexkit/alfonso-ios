import Foundation

/// The lock protects only the run-loop handoff and work queued before it is ready.
/// The render thread never holds this lock while creating the stage or drawing a frame.
final class AvatarStageRunLoop: @unchecked Sendable {
    private let lock = NSLock()
    private var loop: CFRunLoop?
    private var pending: [@Sendable () -> Void] = []
    private var stopped = false

    func enqueue(_ work: @escaping @Sendable () -> Void) {
        lock.withLock {
            guard !stopped else { return }
            if let loop {
                CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue, work)
                CFRunLoopWakeUp(loop)
            } else {
                pending.append(work)
            }
        }
    }

    func run(prepare: () -> Bool) {
        precondition(!Thread.isMainThread)
        guard !lock.withLock({ stopped }) else { return }
        guard prepare() else {
            stop()
            return
        }

        let loop = CFRunLoopGetCurrent()!
        // A paused display link cannot keep the run loop alive for resume or stop.
        var context = CFRunLoopSourceContext()
        context.perform = { _ in }
        let keepAlive = CFRunLoopSourceCreate(nil, 0, &context)!
        CFRunLoopAddSource(loop, keepAlive, .defaultMode)
        let shouldRun = lock.withLock {
            guard !stopped else { return false }
            self.loop = loop
            for work in pending { CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue, work) }
            pending.removeAll()
            return true
        }
        if shouldRun { CFRunLoopRun() }
        lock.withLock { self.loop = nil }
        CFRunLoopSourceInvalidate(keepAlive)
    }

    func stop() {
        lock.withLock {
            guard !stopped else { return }
            stopped = true
            pending.removeAll()
            guard let loop else { return }
            CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { CFRunLoopStop(CFRunLoopGetCurrent()) }
            CFRunLoopWakeUp(loop)
        }
    }
}
