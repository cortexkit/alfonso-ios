import OccipitalKit

/// Asks the shared library what the page of a call shows. An output can be a
/// few megabytes, so it's never done on the main thread.
actor CallViewReader {
    static let shared = CallViewReader()

    func shown(_ input: CallViewInput) -> String? {
        shown(input.json)
    }

    func shown(_ json: String) -> String? {
        try? Occipital.callView(json)
    }
}
