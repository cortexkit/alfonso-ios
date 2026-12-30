extension DeviceRules {
    public struct Section: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let rename: Rename?
        public let rows: [Row]
        public let links: [Link]
        public let lines: [SharedSentence]
    }

    public struct Button: Decodable, Equatable, ApprovalPayload {
        public let label: SharedSentence
        public let key: UInt64?
    }

    public struct Rename: Decodable, Equatable, ApprovalPayload {
        public let label: SharedSentence
        public let name: String?
        /// That this is the person's main computer. It stands beside the name and never in what is edited.
        public let main: SharedSentence?
        public let noName: SharedSentence
        public let button: Button?
        public let why: SharedSentence?
        public let ask: SharedSentence
        public let text: SharedSentence
        public let save: SharedSentence
        public let cancel: SharedSentence
    }

    public struct Row: Decodable, Equatable, ApprovalPayload {
        public enum Icon: String, Decodable, Sendable { case computer, phone, unknown }

        public let id: String
        public let icon: Icon
        public let name: SharedSentence
        public let details: [SharedSentence]
        public let button: Button?
        public let why: SharedSentence?
    }

    public struct Link: Decodable, Equatable, ApprovalPayload {
        public let left: String
        public let right: String
        public let text: SharedSentence
        public let button: Button?
        public let why: SharedSentence?
    }

    public struct Question: Decodable, Equatable, ApprovalPayload {
        public let title: SharedSentence
        public let texts: [SharedSentence]
        public let yes: SharedSentence
        public let no: SharedSentence
    }
}
