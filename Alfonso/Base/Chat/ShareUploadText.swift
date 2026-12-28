import Foundation

/// Both senders present uploaded files as paths the agent can read with its tools.
package enum ShareUploadText {
    package static func messageText(_ typedText: String, uploadedPaths: [String]) -> String {
        guard !uploadedPaths.isEmpty else { return typedText }
        let references = uploadedPaths.map { "Uploaded file: \($0)" }.joined(separator: "\n")
        return typedText.isEmpty ? references : typedText + "\n\n" + references
    }
}
