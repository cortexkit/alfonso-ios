import Foundation

extension SendingRules {
    /// What the rules need to draw a message in the app's language. Names are labels only, not decisions about a message.
    public struct Around: Encodable, Equatable, Sendable {
        public let languages: [String]
        public let device: Device
        public let isOffline: Bool
        public let computers: [String: String]
        public let fonsos: [String: String]
        public let rooms: [NamedRoom]
        public let models: [NamedModel]
        public let fonsoIsOn: String?
        public let thisComputer: String?

        public init(languages: [String] = [], device: Device = .iPhone, isOffline: Bool = false,
                    computers: [String: String] = [:], fonsos: [String: String] = [:], rooms: [NamedRoom] = [],
                    models: [NamedModel] = [], fonsoIsOn: String? = nil, thisComputer: String? = nil) {
            self.languages = languages
            self.device = device
            self.isOffline = isOffline
            self.computers = computers
            self.fonsos = fonsos
            self.rooms = rooms
            self.models = models
            self.fonsoIsOn = fonsoIsOn
            self.thisComputer = thisComputer
        }
    }

    public enum Device: String, Encodable, Equatable, Sendable {
        case androidPhone = "android_phone"
        case iPhone = "iphone"
        case iPad = "ipad"
        case computer
    }

    public struct NamedRoom: Encodable, Equatable, Sendable {
        public let room: Room
        public let name: String
        public init(room: Room, name: String) { self.room = room; self.name = name }
    }

    public struct NamedModel: Encodable, Equatable, Sendable {
        public let provider: String
        public let model: String
        public let name: String
        public init(provider: String, model: String, name: String) { self.provider = provider; self.model = model; self.name = name }
    }

    public struct Says: Decodable, Equatable, Sendable {
        public let title: SharedSentence?
        public let text: SharedSentence?
        public let help: Help?
        /// What the computer said about a reason that the shared words don't know, or in somebody else's words. English, to be copied.
        public let details: String?
        public let buttons: [Button]
    }

    public struct Button: Decodable, Equatable, Sendable {
        public let command: Command
        public let label: SharedSentence
    }

    public enum Help: Decodable, Equatable, Sendable {
        case step(CauseWords.Step), models
        case installProgram(program: String), switchProgramOn(program: String)
        case chooseFolder(path: String?), allowProjectFiles, other(String)

        public init(from decoder: any Decoder) throws {
            let tag = try SendingTag(decoder)
            switch tag.name {
            case "step":
                let word: String = try tag.contents().field("step")
                self = CauseWords.Step(rawValue: word).map(Self.step) ?? .other(word)
            case "models": self = .models
            case "installProgram": self = .installProgram(program: try tag.contents().field("program"))
            case "switchProgramOn": self = .switchProgramOn(program: try tag.contents().field("program"))
            case "chooseFolder": self = .chooseFolder(path: try tag.contents().optional("path"))
            case "allowProjectFiles": self = .allowProjectFiles
            default: self = .other(tag.word)
            }
        }
    }
}
