#if DEBUG
import Darwin

/// Measures the current task footprint for one share, not the process's
/// lifetime peak (which may have been set before the share started).
@MainActor
package final class ShareFootprintProbe {
    package struct Measurement {
        package let start: UInt64
        package private(set) var maximum: UInt64
        package private(set) var iterations = 0

        package init(start: UInt64) {
            self.start = start
            maximum = start
        }

        package var rise: UInt64 { maximum - start }

        package mutating func record(_ footprint: UInt64, atIterationEnd: Bool) {
            maximum = max(maximum, footprint)
            if atIterationEnd { iterations += 1 }
        }
    }

    package enum Failure: Error {
        case taskInfo(kern_return_t)
        case noIterations
    }

    private let work = MainRunLoopWork()
    private var measurement: Measurement
    private var failure: (any Error)?

    package init() throws {
        measurement = try Measurement(start: Self.currentFootprint())
        work.start { [weak self] _, _ in self?.sample(atIterationEnd: true) }
    }

    package func stop() { work.stop() }

    package func finish() throws -> Measurement {
        // Done unmounts the screen on the same pass, before the observer runs.
        sample(atIterationEnd: false)
        stop()
        if let failure { throw failure }
        guard measurement.iterations > 0 else { throw Failure.noIterations }
        return measurement
    }

    private func sample(atIterationEnd: Bool) {
        guard failure == nil else { return }
        do { try measurement.record(Self.currentFootprint(), atIterationEnd: atIterationEnd) }
        catch { failure = error }
    }

    private static func currentFootprint() throws -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { throw Failure.taskInfo(status) }
        return info.phys_footprint
    }
}
#endif
