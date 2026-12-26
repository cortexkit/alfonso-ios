/// Shared by the app and share extension so saved shares follow the current reader.
enum ChatRouting {
    static let readerModule = "occipital"

    /// Entorhinal's session bindings identify the host, not the module serving chat operations.
    enum Runner {
        static let broca = "broca"
        static let thalamus = "thalamus-harness"
        static let pi = "thalamus-pi"
        /// Runners whose chats Occipital serves. Any other runner gets no route,
        /// so its chat neither reads nor sends.
        static let readThroughOccipital: Set<String> = [broca, thalamus, pi]
    }
}
