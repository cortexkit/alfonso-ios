import AvatarCore
import AvatarKit
import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

/// Counts the generator's calls, and how many ran on the main thread, from
/// whichever thread it runs on.
final class AvatarGenerationTally: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var onMain = 0

    var generator: AvatarRenderer.Generator {
        { [self] genome, type, version, mood, sizePx, options in
            record()
            return try AvatarRenderer.builtInGenerator(genome, type, version, mood, sizePx, options)
        }
    }

    private func record() {
        lock.lock()
        count += 1
        if pthread_main_np() != 0 { onMain += 1 }
        lock.unlock()
    }

    var calls: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    var mainThreadCalls: Int {
        lock.lock()
        defer { lock.unlock() }
        return onMain
    }
}
