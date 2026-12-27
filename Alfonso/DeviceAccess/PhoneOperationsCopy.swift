import Foundation

enum PhoneOperationsCopy {
    static let row = String(localized: .DeviceAccess.reachTitle)
    static let footer = String(localized: .DeviceAccess.reachChangeOnDesktop)

    struct Text: Equatable, Hashable {
        let value: String
        var code: String? = nil
        var codeStart: Int = 0

        init(_ value: String) { self.value = value }

        /// `sentence` puts the code into its words.
        init(code: String, in sentence: (String) -> String = { $0 }) {
            // A mark finds the code, whose letters may also stand elsewhere in the sentence.
            let mark = "\u{E000}"
            let marked = sentence(mark + code) as NSString
            let start = marked.range(of: mark, options: .literal)
            value = marked.replacingCharacters(in: start, with: "")
            self.code = code
            codeStart = start.location
        }
    }

    struct Row: Equatable {
        let title: Text
        var detail: Text? = nil
        var status: String? = nil
    }

    static func summary(_ answer: PhoneOperations?) -> String? {
        guard let count = answer?.modules.count else { return nil }
        return String(localized: .DeviceAccess.reachModules(count: count))
    }

    static func answerStatus(failed: Bool, checkedAt: Date?, computer: String?) -> String? {
        guard failed else { return nil }
        guard let checkedAt else { return String(localized: .DeviceAccess.bellComputerSilent(computer: computer)) }
        return String(localized: .DeviceAccess.permNotSince(time: checkedAt.formatted(date: .omitted, time: .shortened)))
    }

    static func module(_ module: PhoneOperations.Module) -> Row {
        let status = module.viewOnly && (module.state == "on" || module.state == "mixed")
            ? String(localized: .DeviceAccess.reachView) : aggregateStatus(module.state)
        return Row(title: Text(module.displayName), status: status)
    }

    static func group(_ group: PhoneOperations.Group) -> Row {
        Row(title: Text(group.title), detail: group.description.map { Text($0) }, status: aggregateStatus(group.state))
    }

    private static func aggregateStatus(_ state: String) -> String? {
        switch state {
        case "on": String(localized: .DeviceAccess.reachAll)
        case "mixed": String(localized: .DeviceAccess.reachSome)
        case "off": String(localized: .DeviceAccess.reachOff)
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
            case "on": Row(title: title, detail: detail, status: String(localized: .DeviceAccess.reachOn))
            case "off": Row(title: title, detail: detail, status: String(localized: .DeviceAccess.reachOff))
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
                guard let first = names.first else { return Text(String(localized: .DeviceAccess.reachNotAvailable)) }
                func needs(_ name: String) -> String {
                    names.count > 1 ? String(localized: .DeviceAccess.reachLacksMore(name: name, count: names.count - 1))
                        : String(localized: .DeviceAccess.reachLacks(name: name))
                }
                if let code = first.code { return Text(code: code, in: needs) }
                return Text(needs(first.value))
            case "module_not_running":
                return Text(String(localized: .DeviceAccess.reachModuleStopped(name: module.displayName)))
            case "release_build_required":
                return Text(String(localized: .DeviceAccess.reachRelease))
            default:
                return Text(String(localized: .DeviceAccess.reachNotAvailable))
            }
        }
    }
}
