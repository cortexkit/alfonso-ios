import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct ToolPageFileTitleTests {
    @Test(arguments: ["read", "edit", "write"])
    func fileToolsChooseTheFirstNonemptyPath(_ tool: String) {
        #expect(ToolPageFileTitle.resolve(tool: tool, input: [
            "filePath": "/Users/Shared/a.swift", "path": "b.swift", "target": "c.swift",
        ], truncated: ["content", "path"]) == .init(name: "a.swift", folder: "/Users/Shared"))
        #expect(ToolPageFileTitle.resolve(tool: tool, input: [
            "filePath": "", "path": "Sources/b.swift", "target": "c.swift",
        ], truncated: []) == .init(name: "b.swift", folder: "Sources"))
        #expect(ToolPageFileTitle.resolve(tool: tool, input: [
            "filePath": false, "path": "", "target": "c.swift",
        ], truncated: []) == .init(name: "c.swift", folder: nil))
        #expect(ToolPageFileTitle.resolve(tool: tool, input: [
            "filePath": "src/cut", "path": "other.swift",
        ], truncated: ["filePath"]) == nil)
    }

    @Test(arguments: ["", ".", "..", "Sources/", "Sources\\"])
    func directoryMarkersDoNotNameFiles(_ path: String) {
        #expect(ToolPageFileTitle.resolve(tool: "edit", input: ["path": path], truncated: []) == nil)
    }

    @Test func outlineAndImportOnlyLookAtTheirOwnPathField() {
        let input = ["target": "src/Outline.swift", "path": "lib/Import.swift", "filePath": "wrong.swift"]
        #expect(ToolPageFileTitle.resolve(tool: "outline", input: input, truncated: ["path"])
            == .init(name: "Outline.swift", folder: "src"))
        #expect(ToolPageFileTitle.resolve(tool: "outline", input: input, truncated: ["target"]) == nil)
        #expect(ToolPageFileTitle.resolve(tool: "aft_outline", input: input, truncated: ["path"])
            == .init(name: "Outline.swift", folder: "src"))
        #expect(ToolPageFileTitle.resolve(tool: "aft_import", input: input, truncated: ["target"])
            == .init(name: "Import.swift", folder: "lib"))
        #expect(ToolPageFileTitle.resolve(tool: "aft_outline", input: input, truncated: ["target"]) == nil)
        #expect(ToolPageFileTitle.resolve(tool: "aft_import", input: input, truncated: ["path"]) == nil)
        #expect(ToolPageFileTitle.resolve(tool: "bash", input: input, truncated: []) == nil)
    }

    @Test(arguments: ["patch", "apply_patch"])
    func patchToolsChooseOneTextFieldAndIgnoreMoveDestinations(_ tool: String) {
        let move = "*** Begin Patch\r\n*** Update File: src/Old.swift\r\n*** Move to: other/New.swift\r\n*** End Patch"
        let add = "*** Add File: Added.swift\n+*** Delete File: Not a header.swift"
        let delete = "*** Delete File: src/Deleted.swift"
        #expect(ToolPageFileTitle.resolve(tool: tool, input: ["patchText": move, "patch": add, "input": delete],
            truncated: ["input"]) == .init(name: "Old.swift", folder: "src"))
        #expect(ToolPageFileTitle.resolve(tool: tool, input: ["patchText": "", "patch": add, "input": delete],
            truncated: []) == .init(name: "Added.swift", folder: nil))
        #expect(ToolPageFileTitle.resolve(tool: tool, input: ["input": delete], truncated: [])
            == .init(name: "Deleted.swift", folder: "src"))
        #expect(ToolPageFileTitle.resolve(tool: tool, input: ["patchText": move, "patch": add],
            truncated: ["patchText"]) == nil)
        #expect(ToolPageFileTitle.resolve(tool: tool, input: ["input": "*** Move to: New.swift"], truncated: []) == nil)
        #expect(ToolPageFileTitle.resolve(tool: tool, input: ["input": "*** Add File: src/"], truncated: []) == nil)
    }

    @Test func multiplePatchFilesUseOnlyWholeSharedFolderComponents() {
        let cases: [(String, String, String?)] = [
            ("src/a/X.swift", "src/b/Y.swift", "src"),
            ("src/a/X.swift", "src/a/Y.swift", "src/a"),
            ("/a/x", "/b/y", nil),
            ("a/x", "/a/y", nil),
            ("x.rs", "src/y.rs", nil),
            ("src/ab/x", "src/abc/y", "src"),
            ("~/w/a/x", "~/w/b/y", "~/w"),
        ]
        for (first, second, folder) in cases {
            let patch = "*** Add File: \(first)\n*** Delete File: \(second)"
            #expect(ToolPageFileTitle.resolve(tool: "patch", input: ["patchText": patch], truncated: [])
                == .init(name: "2 files", folder: folder), "\(first) and \(second)")
        }
        let patch = "*** Update File: /a/b/x\n*** Delete File: /a/b/y\n*** Add File: /a/c/z"
        #expect(ToolPageFileTitle.resolve(tool: "patch", input: ["patchText": patch], truncated: [])
            == .init(name: "3 files", folder: "/a"))
        #expect(ToolPageFileTitle.resolve(tool: "patch", input: ["patchText": patch], truncated: ["patchText"]) == nil)
    }

    @Test func titleUsesOnlyProjectedInputAndItsTruncationList() {
        var call = AgentToolCall(name: "write", argumentsJSON: #"{"path":"whole.swift"}"#,
                                 argumentsTruncated: false, outputBytes: nil, index: 0)
        #expect(call.pageFileTitle == nil)
        call.input = #"{"path":"drafts/projected.swift"}"#
        #expect(call.pageFileTitle == .init(name: "projected.swift", folder: "drafts"))
        call.inputTruncatedFields = ["path"]
        #expect(call.pageFileTitle == nil)
    }
}
