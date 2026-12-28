import OccipitalKit

/// Keeps OccipitalKit imports in the engine while exposing its stateless
/// text-reference matcher to presentation code.
package enum OccipitalReferenceResolver {
    package static func references(in text: String, project: String) throws -> String {
        try Occipital.textReferences(in: text, project: project)
    }
}
