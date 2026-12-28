/// The model for the session's next message, not the model that answered a turn.
package struct SessionNextSendModel: Equatable, Sendable {
    package let provider: String?
    package let model: String
    package let variant: String?
    /// The vendor's effort when none was chosen. It is not a picker selection.
    package let defaultVariant: String?

    package init(provider: String?, model: String, variant: String?, defaultVariant: String? = nil) {
        self.provider = provider
        self.model = model
        self.variant = variant
        self.defaultVariant = defaultVariant
    }

    package static func decode(_ raw: Any?) -> Self? {
        guard let fields = raw as? [String: Any], let model = nonEmpty(fields["model"]) else { return nil }
        return Self(provider: nonEmpty(fields["provider"]), model: model,
                    variant: nonEmpty(fields["variant"]), defaultVariant: nonEmpty(fields["defaultVariant"]))
    }

    private static func nonEmpty(_ value: Any?) -> String? {
        (value as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
}
