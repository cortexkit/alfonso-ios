import Foundation

/// A line of text that knows which Fonso each name in it belongs to, so a page can draw that Fonso's
/// creature directly before the name. Searching the finished line for a name would find the wrong place when
/// a flow or a computer has the same name, so the place is recorded while the line is written.
package struct AgentNameLine: Equatable {
    package struct Name: Equatable {
        package let agentID: String
        /// Where the name starts, in UTF-16 units, as attributed strings count.
        package let location: Int

        package init(agentID: String, location: Int) {
            self.agentID = agentID
            self.location = location
        }
    }

    package let text: String
    package let names: [Name]

    package init(_ text: String, names: [Name] = []) {
        self.text = text
        self.names = names
    }

    /// A line that is nothing but a Fonso's name. With no id it is plain text.
    package init(name: String, agentID: String?) {
        self.init(name, names: name.isEmpty ? [] : agentID.map { [Name(agentID: $0, location: 0)] } ?? [])
    }

    /// Writes a line with the wording functions that turn an agent id into a name. `names.name` stands in for
    /// `agentName` and records where each name lands.
    package static func write(agentName: @escaping (String) -> String? = { _ in nil }, _ write: (Names) -> String) -> Self {
        let names = Names(agentName)
        return names.line(from: write(names))
    }

    /// The same for wording that may have nothing to say.
    package static func writeIfAny(agentName: @escaping (String) -> String?, _ write: (Names) -> String?) -> Self? {
        let names = Names(agentName)
        return write(names).map(names.line)
    }

    package final class Names {
        /// Unicode reserves these 32 characters for use inside a program, so no text a person reads has them.
        /// One stands before each name while the line is written and is taken out before anyone sees the line.
        private static let marks = 0xFDD0...0xFDEF
        private let agentName: (String) -> String?
        private var agentIDs: [String] = []

        fileprivate init(_ agentName: @escaping (String) -> String?) { self.agentName = agentName }

        package func name(_ agentID: String) -> String? {
            agentName(agentID).map { mark($0, as: agentID) }
        }

        /// Marks a name the caller already has.
        package func mark(_ name: String, as agentID: String?) -> String {
            guard let agentID, !name.isEmpty, agentIDs.count < Self.marks.count,
                  let mark = UnicodeScalar(Self.marks.lowerBound + agentIDs.count) else { return name }
            agentIDs.append(agentID)
            var marked = String.UnicodeScalarView([mark])
            marked.append(contentsOf: name.unicodeScalars)
            return String(marked)
        }

        fileprivate func line(from marked: String) -> AgentNameLine {
            var text = String.UnicodeScalarView()
            var names: [Name] = []
            var location = 0
            for scalar in marked.unicodeScalars {
                let index = Int(scalar.value) - Self.marks.lowerBound
                if agentIDs.indices.contains(index) {
                    names.append(Name(agentID: agentIDs[index], location: location))
                } else {
                    text.append(scalar)
                    location += UTF16.width(scalar)
                }
            }
            return AgentNameLine(String(text), names: names)
        }
    }
}
