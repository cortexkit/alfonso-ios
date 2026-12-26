import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// Which module id the app addresses its management calls to.
struct ModuleTargetTests {
    /// The exact string is fenced because a syntactically valid near miss resolves nowhere.
    @Test func theManagementModuleIsPrefrontal() throws {
        #expect(FedManagementClient.moduleID == "prefrontal")
        #expect(throws: Never.self) {
            try FedManagementTarget(moduleID: FedManagementClient.moduleID)
        }
    }
}

/// The module ID present in older producer data, independent of app routing.
enum HistoricalPrefrontalSample {
    static func moduleID() throws -> String {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/secret-basic-auth-vectors-v1/named.request.json")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let stamp = json?["stamp"] as? [String: Any]
        let owner = stamp?["owner"] as? [String: Any]
        return try #require(owner?["module_id"] as? String)
    }
}

/// Every management call must use the shared routing function so module overrides
/// cannot be bypassed by one call path.
struct ModuleTargetCallSiteTests {
    /// The call, the tracked call, the upload call, the watch, the
    /// availability check and the request an operator authorization is bound
    /// to each take their module from the one routing function, passing on a
    /// module a caller names.
    @Test func theCallPathsUseTargetRouting() throws {
        let source = try clientSource()
        let addressed = source.components(separatedBy: "target(for: method, module: module)").count - 1
        #expect(addressed == 6,
                "expected call(), callTracked(), uploadCall(), watch(), isOperationAvailable() and operatorRequest() to use target(for:module:)")
        let routesThroughSelector = source.contains("FedManagementTarget(moduleID: Self.moduleSource(for: method, module: module,")
        #expect(routesThroughSelector, "the target must forward the explicit module to the shared selector")
    }

    @Test func explicitModuleWinsOverEveryOverrideAndTheDefault() throws {
        let overrides = FedManagementClient.moduleOverrides
        try #require(!overrides.isEmpty)
        let fallback = "computer-default"
        let explicit = "selected-module"
        try #require(!overrides.values.contains(explicit) && !overrides.values.contains(fallback))
        for operation in FedOperation.allCases {
            let method = operation.rawValue
            let normal = FedManagementClient.moduleSource(for: method, prefrontalModule: fallback)
            let selected = FedManagementClient.moduleSource(for: method, module: explicit, prefrontalModule: fallback)
            #expect(normal.moduleID == (overrides[method] ?? fallback), "\(method)")
            #expect(selected.moduleID == explicit, "\(method)")
        }
    }

    /// The scan must reach the real source rather than pass over an empty fixture.
    @Test func theScanReachesTheClientSource() throws {
        let source = try clientSource()
        #expect(source.count > 5_000, "expected the client source, read \(source.count) characters")
        #expect(source.contains("actor FedManagementClient"))
        #expect(source.contains("static let moduleID = PrefrontalModule.id"))
    }

    private func clientSource() throws -> String {
        let path = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Alfonso/Fed/FedManagementClient.swift")
        return try String(contentsOf: path, encoding: .utf8)
    }
}
