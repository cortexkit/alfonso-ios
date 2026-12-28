/// Shared by the app and share extension so saved shares follow the current reader.
package enum ChatRouting {
    package static let readerModule = "occipital"

    /// Entorhinal's session bindings identify the host, not the module serving chat operations.
    package enum Runner {
        package static let broca = "broca"
        package static let thalamus = "thalamus-harness"
        package static let pi = "thalamus-pi"
        /// Runners whose chats Occipital serves. Any other runner gets no route,
        /// so its chat neither reads nor sends.
        package static let readThroughOccipital: Set<String> = [broca, thalamus, pi]
    }
}
