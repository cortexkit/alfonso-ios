import Foundation

/// The path of a file or folder on the computer, which may run macOS, Linux or
/// Windows. The phone can't look the path up, so it's only read as text: every
/// piece is cut out of the path as the computer sent it.
///
/// A path is a Windows path only if it begins with a drive (`C:\` or `C:/`) or
/// with `\\`. In a macOS or Linux path a backslash is an ordinary character of
/// a name, so it separates names in a Windows path only.
package struct ComputerPath: Sendable {
    package let text: String
    package let isWindows: Bool
    /// Whether the path begins with `/`, a drive, or `\\server\share`.
    package let isAbsolute: Bool
    /// `/`, `C:\` or `\\server\share`, or empty for a relative path.
    package let root: String
    /// Every name after the root, with an empty one where two separators meet
    /// or where the path ends in one.
    package let names: [Substring]

    /// Nothing in a relative path tells which computer it came from. `others`
    /// are paths from the same record: a relative path is split as a Windows
    /// path only if one of them is an absolute Windows path.
    package init(_ text: String, beside others: [String] = []) {
        self.text = text
        let scalars = text.unicodeScalars
        var rest = scalars[...]
        if let drive = Self.driveEnd(scalars) {
            (isWindows, isAbsolute) = (true, true)
            rest = scalars[drive...]
            root = String(text[..<drive])
        } else if scalars.starts(with: "\\\\".unicodeScalars) {
            isWindows = true
            let server = scalars.dropFirst(2).prefix { !Self.isWindowsSeparator($0) }
            let share = scalars[server.endIndex...].dropFirst().prefix { !Self.isWindowsSeparator($0) }
            // `\\?\` and `\\.\` begin Windows' own device names, not a server's.
            isAbsolute = scalars[server.endIndex...].first == "\\"
                && !["", ".", "..", "?"].contains(String(server)) && !["", ".", ".."].contains(String(share))
            rest = scalars[share.endIndex...].dropFirst()
            root = String(text[..<share.endIndex])
        } else {
            isWindows = scalars.first != "/" && others.contains {
                let other = ComputerPath($0)
                return other.isWindows && other.isAbsolute
            }
            isAbsolute = text.hasPrefix("/")
            root = scalars.first == "/" ? "/" : ""
            rest = scalars.dropFirst(root.isEmpty ? 0 : 1)
        }
        let isWindows = isWindows
        names = rest.split(omittingEmptySubsequences: false) { $0 == "/" || isWindows && $0 == "\\" }.map { Substring($0) }
    }

    /// Whether the phone may ask the computer to check or read this path when
    /// the path comes from a Fonso's words, a tool's output or a notice.
    ///
    /// Opening `\\server\share` makes Windows sign in at that server as the
    /// person, so such a path could send their sign-in to a stranger. Windows
    /// also takes `//server/share`, a mix of the two slashes and `\??\` for such
    /// a path. The phone can't tell which system a path is from by a leading
    /// slash, so it leaves all of these out on every computer. Only the two
    /// names of Windows' own Linux folders stay on the computer.
    package var mayBeRead: Bool {
        let start = Array(text.unicodeScalars.prefix(2))
        guard start.first == "\\" else {
            return start.first != "/" || !start.dropFirst().contains(where: Self.isWindowsSeparator)
        }
        let server = text.dropFirst(2).prefix { $0 != "\\" }.lowercased()
        return isAbsolute && Self.linuxServers.contains(server)
    }

    /// The servers under which Windows shows the folders of the Linux systems
    /// it runs itself.
    private static let linuxServers: Set<String> = ["wsl$", "wsl.localhost"]

    /// The names after the root, without the empty ones.
    package var parts: [Substring] { names.filter { !$0.isEmpty } }

    /// The last part, or the root when nothing follows it.
    package var name: String {
        isWindows ? parts.last.map(String.init) ?? root : (text as NSString).lastPathComponent
    }

    /// The path without its last part. A root is its own folder, and a
    /// relative path of one name has an empty one.
    package var folder: String {
        guard isWindows else { return (text as NSString).deletingLastPathComponent }
        return parts.dropLast().last.map { String(text[..<$0.endIndex]) } ?? root
    }

    /// The letters after the last dot of the file's name, or nothing.
    package var fileExtension: String { ((isWindows ? name : text) as NSString).pathExtension }

    /// Whether `scalar` separates the names of this path.
    package func separates(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "/" || isWindows && scalar == "\\"
    }

    /// The path cut where a line may break, which is after each separator. The
    /// two backslashes before a server stay with its name, because alone at the
    /// end of a line they don't read as part of the path.
    package var linePieces: [Substring] {
        let scalars = text.unicodeScalars
        var pieces: [Substring] = []
        var start = scalars.startIndex
        let first = isWindows && root.hasPrefix("\\\\") ? scalars.index(start, offsetBy: 2) : start
        for index in scalars.indices[first...] where separates(scalars[index]) {
            let next = scalars.index(after: index)
            pieces.append(text[start..<next])
            start = next
        }
        if start < scalars.endIndex { pieces.append(text[start...]) }
        return pieces
    }

    /// The deepest folder that holds all of these Windows files, as the first
    /// of them writes it. Nil when they share none.
    package static func sharedWindowsFolder(of files: [ComputerPath]) -> String? {
        guard let first = files.first,
              files.allSatisfy({ $0.isWindows && $0.root == first.root }) else { return nil }
        var shared = first.parts.dropLast()
        for file in files.dropFirst() {
            shared = shared.prefix(zip(shared, file.parts.dropLast()).prefix { $0 == $1 }.count)
        }
        let folder = shared.last.map { String(first.text[..<$0.endIndex]) } ?? first.root
        return folder.isEmpty ? nil : folder
    }

    private static func isWindowsSeparator(_ scalar: Unicode.Scalar) -> Bool { scalar == "\\" || scalar == "/" }

    /// Resolves a tool's path without giving a URL parser any of its characters.
    /// An absolute name stands on its own. A relative name cannot climb above
    /// the advertised folder, even if later components would bring it back.
    package static func readableFile(_ raw: String, below folder: String?) -> String? {
        guard !raw.isEmpty, !raw.utf8.contains(0) else { return nil }
        let path = ComputerPath(raw, beside: folder.map { [$0] } ?? [])
        if path.isAbsolute { return path.mayBeRead && !path.parts.isEmpty ? raw : nil }
        guard let folder, !folder.utf8.contains(0) else { return nil }
        let base = ComputerPath(folder)
        guard base.isAbsolute, base.mayBeRead else { return nil }
        // A rooted or drive-relative name depends on a drive's working
        // directory on Windows. A backslash in a Unix name stays literal.
        if path.isWindows, !path.mayBeRead || raw.utf8.dropFirst().first == 58 { return nil }
        var relative: [Substring] = []
        for part in path.parts {
            switch part {
            case ".": continue
            case "..":
                guard !relative.isEmpty else { return nil }
                relative.removeLast()
            default:
                // Windows can remove spaces and dots from a component. An
                // ambiguous dot component cannot establish containment.
                if path.isWindows, part.utf8.allSatisfy({ $0 == 46 || $0 == 32 }) { return nil }
                relative.append(part)
            }
        }
        guard !relative.isEmpty else { return nil }
        let separator = base.isWindows ? "\\" : "/"
        let join = folder.unicodeScalars.last.map(base.separates) == true ? "" : separator
        return folder + join + relative.joined(separator: separator)
    }

    /// Where the drive that begins `scalars`, such as `C:\`, ends.
    private static func driveEnd(_ scalars: String.UnicodeScalarView) -> String.Index? {
        let drive = scalars.prefix(3)
        guard drive.count == 3, let letter = drive.first, let separator = drive.last,
              letter.isASCII, letter.properties.isAlphabetic,
              drive.dropFirst().first == ":", isWindowsSeparator(separator) else { return nil }
        return drive.endIndex
    }
}
