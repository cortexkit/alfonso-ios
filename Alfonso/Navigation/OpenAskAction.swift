/// A page names the ask; its container decides how and where to open it.
struct OpenAskAction {
    let perform: ((String) -> Void)?

    func callAsFunction(_ requestID: String) {
        perform?(requestID)
    }
}
