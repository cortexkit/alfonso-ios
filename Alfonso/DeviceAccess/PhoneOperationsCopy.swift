import Foundation

enum PhoneOperationsCopy {
    static let row = "What this phone may use"
    static let footer = "To change what this phone may use, open Computers on the desktop app."

    struct Text: Equatable, Hashable {
        let value: String
        var code: String? = nil
        var codeStart: Int = 0

        init(_ value: String) { self.value = value }

        init(code: String, prefix: String = "", suffix: String = "") {
            value = prefix + code + suffix
            self.code = code
            codeStart = prefix.utf16.count
        }
    }

    struct Row: Equatable {
        let title: Text
        var detail: Text? = nil
        var status: String? = nil
    }

    static func summary(_ answer: PhoneOperations?) -> String? {
        guard let count = answer?.modules.count else { return nil }
        return count == 1 ? "1 module" : "\(count) modules"
    }

    static func answerStatus(failed: Bool, checkedAt: Date?, computer: String) -> String? {
        guard failed else { return nil }
        guard let checkedAt else { return "\(computer) isn't answering" }
        return "Not checked since \(checkedAt.formatted(date: .omitted, time: .shortened))"
    }

    static func module(_ module: PhoneOperations.Module) -> Row {
        let status = module.viewOnly && (module.state == "on" || module.state == "mixed")
            ? "View only" : aggregateStatus(module.state)
        return Row(title: Text(module.displayName), status: status)
    }

    static func group(_ group: PhoneOperations.Group) -> Row {
        Row(title: Text(group.title), detail: group.description.map { Text($0) }, status: aggregateStatus(group.state))
    }

    private static func aggregateStatus(_ state: String) -> String? {
        switch state {
        case "on": "All on"
        case "mixed": "Some on"
        case "off": "Off"
        default: nil
        }
    }

    struct Operations {
        private let modules: [String: PhoneOperations.Module]
        private let operations: [PhoneOperations.Requirement: PhoneOperations.Operation]

        init(_ answer: PhoneOperations) {
            modules = Dictionary(answer.modules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var operations: [PhoneOperations.Requirement: PhoneOperations.Operation] = [:]
            for module in answer.modules {
                func index(_ items: [PhoneOperations.Operation]) {
                    for item in items {
                        let key = PhoneOperations.Requirement(module: module.id, surface: item.surface, name: item.name)
                        if operations[key] == nil { operations[key] = item }
                    }
                }
                index(module.operations)
                for group in module.groups { index(group.operations) }
            }
            self.operations = operations
        }

        func row(_ operation: PhoneOperations.Operation, in module: PhoneOperations.Module) -> Row {
            let title = operation.title.map { Text($0) } ?? Text(code: operation.name)
            let detail = operation.description.map { Text($0) }
            return switch operation.state {
            case "on": Row(title: title, detail: detail, status: "On")
            case "off": Row(title: title, detail: detail, status: "Off")
            case "unavailable": Row(title: title, detail: unavailable(operation, in: module))
            default: Row(title: title, detail: detail)
            }
        }

        private func unavailable(_ operation: PhoneOperations.Operation, in module: PhoneOperations.Module) -> Text {
            switch operation.reason {
            case "requires_unavailable":
                var names: [Text] = []
                var seen: Set<String> = []
                for requirement in operation.requires {
                    let required = operations[requirement]
                    guard requirement.surface == nil || required?.state != "on" else { continue }
                    let name: Text
                    if requirement.module == module.id {
                        name = required?.title.map { Text($0) } ?? Text(code: requirement.name)
                    } else {
                        name = modules[requirement.module].map { Text($0.displayName) } ?? Text(code: requirement.module)
                    }
                    if seen.insert(name.value).inserted { names.append(name) }
                }
                guard let first = names.first else { return Text("Not available") }
                let suffix = names.count > 1 ? " and \(names.count - 1) more" : ""
                if let code = first.code { return Text(code: code, prefix: "Not available: needs ", suffix: suffix) }
                return Text("Not available: needs \(first.value)\(suffix)")
            case "module_not_running":
                return Text("Not available: \(module.displayName) isn't running")
            case "release_build_required":
                return Text("Only in the release version of the app")
            default:
                return Text("Not available")
            }
        }
    }
}
