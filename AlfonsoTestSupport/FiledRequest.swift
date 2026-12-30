import Foundation
import Testing

/// A request as a module files it with Approvals (`consent.request`), turned into the card that Approvals serves for it.
enum FiledRequest {
    private static let members = [
        "kind": "kind", "title": "title", "prompt": "prompt", "facts": "facts", "options": "options", "scope": "scope", "target": "target",
        "default": "default", "no_answer": "noAnswer", "on_expiry": "onExpiry", "late_execution": "lateExecution",
        "material_damage": "materialDamage", "require_presence": "requirePresence", "urgency": "urgency", "flow_decision": "flowDecision",
        "flow_install": "flowInstall", "args_digest": "argsDigest", "capabilities": "capabilities", "explanation": "explanation",
        "dry_run_text": "dryRunText", "source": "source", "warnings": "warnings",
    ]

    static func card(_ asks: [String: Any], module: String, name: String) -> [String: Any] {
        var card: [String: Any] = [
            "elicitationId": "el_1", "state": "pending", "createdAtMs": 10_000, "expiresAtMs": 86_410_000,
            "subject": ["label": "reserved:\(module)"], "requesterLabel": "reserved:\(module)", "requesterName": name,
        ]
        for (filed, served) in members { card[served] = asks[filed] }
        return card
    }
}
