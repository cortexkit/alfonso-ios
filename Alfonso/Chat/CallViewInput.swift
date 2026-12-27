import Foundation

/// What the app knows of one call, as the shared library reads it to describe
/// the call's page. Only the page of a call whose module sent none needs it.
struct CallViewInput: Equatable, Sendable {
    let json: String
    /// Whether what the call was given is known only in part.
    let isShortened: Bool

    /// `call` is the chat's row and `whole` the call as it was read by itself,
    /// which is missing while a call runs or when it couldn't be read.
    init?(call: AgentToolCall, whole: AgentToolCall?, records: ToolCallRecordsReply, detail: ToolCallDetailReply? = nil,
          isRunning: Bool, author: (id: String, name: String?)?, names: [String: String],
          now: Date = Date(), zone: TimeZone = .current) {
        let shown = whole ?? call
        let held = call.callKey.flatMap { records.calls[$0] }
        let started = whole?.startedAtMs ?? call.startedAtMs
        let isError = whole?.resultIsError ?? call.resultIsError
        let unanswered = whole?.unanswered ?? call.unanswered
        let output = whole?.output ?? call.output
        // A row's arguments can be cut although every field of its input came whole.
        let isWhole = !shown.argumentsTruncated && !shown.argumentsJSON.isEmpty
        let fields = shown.inputTruncatedFields.isEmpty ? shown.input : nil
        let arguments = isWhole ? shown.argumentsJSON : fields ?? shown.argumentsJSON
        isShortened = !isWhole && fields == nil && (shown.argumentsTruncated || !shown.inputTruncatedFields.isEmpty)

        func minutes(at date: Date) -> Int { zone.secondsFromGMT(for: date) / 60 }
        var members: [String: Any] = [
            "tool": call.name,
            "input": ["text": arguments, "shortened": isShortened],
            "runs": isRunning,
            "now": Int64(now.timeIntervalSince1970 * 1_000),
            "zone": ["now": minutes(at: now),
                     "at": minutes(at: started.map { Date(timeIntervalSince1970: Double($0) / 1_000) } ?? now)],
            "names": names,
            "page": "none",
            "media": shown.resultFiles.map { file in
                ["mime": file.mime, "sha256": file.id, "bytes": file.bytes, "width": file.width, "height": file.height]
                    .compactMapValues { $0 }
            },
        ]
        if output != nil || shown.outputBytes != nil {
            members["output"] = ["text": output as Any?, "bytes": (whole?.outputBytes ?? call.outputBytes) as Any?,
                                "shortened": shown.outputWasTruncated].compactMapValues { $0 }
        }
        members["status"] = !isRunning && unanswered == nil && isError != true && output != nil ? "completed" : nil
        members["isError"] = isError
        members["unanswered"] = unanswered
        members["startedAtMs"] = started
        members["finishedAtMs"] = whole?.finishedAtMs ?? call.finishedAtMs
        members["record"] = (held?.record ?? held?.start).flatMap(ToolCallJSON.decode)
        members["completion"] = held?.completion.flatMap(ToolCallJSON.decode)
        members["detail"] = (detail?.callKey == call.callKey ? detail?.detail : nil).flatMap(ToolCallJSON.decode)
        members["author"] = author?.name
        members["authorId"] = author?.id
        guard let json = ToolCallJSON.encode(members) else { return nil }
        self.json = json
    }
}
