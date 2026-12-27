import Foundation

struct ToolPageFileTitle: Equatable, Sendable {
    let name: String
    let folder: String?

    static func resolve(tool: String, input: [String: Any], truncated: [String]) -> Self? {
        let keys: [String]
        switch tool {
        case "read", "edit", "write": keys = ["filePath", "path", "target"]
        case "patch", "apply_patch": keys = ["patchText", "patch", "input"]
        case "outline", "aft_outline": keys = ["target"]
        case "aft_import": keys = ["path"]
        default: return nil
        }

        for key in keys {
            guard let value = input[key] as? String, !value.isEmpty else { continue }
            guard !truncated.contains(key) else { return nil }
            if tool == "patch" || tool == "apply_patch" { return patchTitle(value) }
            return fileTitle(value)
        }
        return nil
    }

    private static func fileTitle(_ path: String) -> Self? {
        guard !path.isEmpty, path != ".", path != "..", !path.hasSuffix("/"), !path.hasSuffix("\\") else { return nil }
        let computerPath = ComputerPath(path)
        if computerPath.isWindows {
            return computerPath.parts.isEmpty ? nil : Self(name: computerPath.name, folder: computerPath.folder)
        }
        guard let slash = path.lastIndex(of: "/") else { return Self(name: path, folder: nil) }
        return Self(name: String(path[path.index(after: slash)...]),
                    folder: slash == path.startIndex ? nil : String(path[..<slash]))
    }

    private static func patchTitle(_ text: String) -> Self? {
        let headers = ["*** Update File:", "*** Add File:", "*** Delete File:"]
        let paths = text.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            guard let header = headers.first(where: { line.hasPrefix($0) }) else { return nil }
            return line.dropFirst(header.count).trimmingCharacters(in: .whitespaces)
        }
        guard let first = paths.first else { return nil }
        if paths.count == 1 { return fileTitle(first) }
        return Self(name: String(localized: .Chat.stepFiles(count: paths.count)), folder: sharedFolder(paths))
    }

    private static func sharedFolder(_ paths: [String]) -> String? {
        let computerPaths = paths.map { ComputerPath($0, beside: paths) }
        if computerPaths.contains(where: \.isWindows) { return ComputerPath.sharedWindowsFolder(of: computerPaths) }
        guard let first = paths.first, let folder = fileTitle(first)?.folder else { return nil }
        var common = folder.split(separator: "/", omittingEmptySubsequences: false)
        for path in paths.dropFirst() {
            guard let folder = fileTitle(path)?.folder else { return nil }
            let parts = folder.split(separator: "/", omittingEmptySubsequences: false)
            let count = zip(common, parts).prefix { $0.0 == $0.1 }.count
            common = Array(common.prefix(count))
        }
        let shared = common.joined(separator: "/")
        return shared.isEmpty ? nil : shared
    }
}

extension AgentToolCall {
    var pageFileTitle: ToolPageFileTitle? {
        guard let input, let object = ToolCallJSON.decode(input) as? [String: Any] else { return nil }
        return ToolPageFileTitle.resolve(tool: name, input: object, truncated: inputTruncatedFields)
    }
}
