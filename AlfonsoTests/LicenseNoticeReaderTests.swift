import Foundation
import Testing
@testable import Alfonso

struct LicenseNoticeReaderTests {
    @Test func trialContainsEveryRustLibraryAndTheStandardLibrary() throws {
        // Keep the trial separate from the app resource so release updates don't change this test.
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/licenses/THIRD-PARTY-NOTICES.trial.md")
        let notices = try LicenseNotice.read(String(contentsOf: url, encoding: .utf8))
        // 219 libraries by name and version, and the standard library as one.
        #expect(notices.count == 220)
        #expect(notices.first?.name == "accesskit")
        let standard = try #require(notices.first { $0.name == "Rust standard library" })
        #expect(standard.version == "1.99.0")
        #expect(standard.rowLicense == "Several licenses")
        #expect(standard.licenses.contains("Unicode-3.0"))
        #expect(standard.body.contains("Copyright: 1991-2024 Unicode, Inc"))
        #expect(standard.body.contains("UNICODE LICENSE V3"))
        #expect(standard.sources.contains { $0.absoluteString == "https://docs.rs/crate/fortanix-sgx-abi/0.6.1/source/" })
        #expect(notices.filter { $0.name == "zerocopy" }.map(\.version) == ["0.8.65", "0.8.66"])

        let project = try #require(notices.first { $0.name == "moxcms" })
        let shared = try #require(notices.first { $0.name == "pxfm" })
        #expect(project.licenses == ["Apache-2.0"])
        #expect(project.body.hasPrefix(" "))
        #expect(project.body.split(separator: "\n").first?.trimmingCharacters(in: .whitespaces) == "Apache License")
        #expect(project.body == shared.body)
        let resvg = try #require(notices.first { $0.name == "resvg" })
        #expect(resvg.sources.map(\.absoluteString) == [
            "https://github.com/RazrFalcon/resvg", "https://docs.rs/crate/resvg/0.44.0/source/",
        ])
    }

    @Test func theAppsOwnListIsReadableAndNamesNoInternalLicenseIds() throws {
        let notices = try LicenseNotice.readBundled()
        #expect(notices.count > 200)
        #expect(!notices.contains { $0.rowLicense.contains("LicenseRef") || $0.licenseLine.contains("LicenseRef") })
        let fft = try #require(notices.first { $0.name.contains("Ooura") })
        #expect(fft.rowLicense == "Its own license")
        #expect(fft.body.contains("Takuya OOURA"))
        let root = try #require(notices.first { $0.body.contains("Wilco Dijkstra") })
        #expect(root.rowLicense == "Public domain")
    }

    @Test func readsAllProducerSectionsWithoutTurningAttributionsIntoRows() throws {
        let notices = try LicenseNotice.read(Self.full)
        #expect(notices.map(\.name) == ["a-bundled", "A[ct]", "extra-crate", "other", "Rust standard library", "Zed"])
        let act = try #require(notices.first { $0.name == "A[ct]" })
        #expect(act.licenseLine == "MIT AND Unicode-3.0")
        #expect(act.rowLicense == "MIT AND Unicode-3.0")
        #expect(act.body.contains("This package has no license file. The standard text is shown.\nCopyright holders: A <person@example.org>.\n\n  MIT terms"))
        #expect(act.body.contains("LICENSE_Addendum\n\nextra terms"))
        #expect(act.body.contains("NOTICE.txt\n\nApache notice"))
        #expect(act.body.contains("This package has no such license file. The text comes from the repository, commit 1234, LICENSE."))
        #expect(act.links.map(\.url.absoluteString) == ["https://example.org/shared"])
        let zed = try #require(notices.last)
        #expect(zed.body == "LICENSE_A\n\nfirst\n```\nsecond\n\nLICENSE_B\n\nextra terms")

        let standard = try #require(notices.first { $0.name == "Rust standard library" })
        #expect(standard.version == "1.99.0-nightly")
        #expect(standard.body.contains("core — MIT\nCopyright: Someone.\n\n  MIT terms\n\nextra terms"))
        #expect(standard.body.contains("internal 2.0.0 — MPL-2.0\nAuthors: A Person\nSource code for this version.\n\nother license"))
        #expect(standard.sources.map(\.absoluteString) == [
            "https://github.com/rust-lang/rust/tree/1.99.0-nightly/library", "https://example.org/internal/source",
        ])

        let other = try #require(notices.first { $0.name == "other" })
        #expect(other.sources.map(\.absoluteString) == ["https://example.org/other%28src%29", "https://example.org/other/source"])
        #expect(other.body.contains("The source has no license file. It declares its license here. The standard text is shown.\n"))
        #expect(other.body.contains("Copyright holders: the authors of other, project.\n\nother license"))
        let labels = other.links.map { (other.body as NSString).substring(with: $0.range) }
        #expect(labels == ["here", "project"])
        #expect(other.links.map(\.url.absoluteString) == ["https://example.org/declared", "https://example.org/other%28src%29"])
        let bundled = try #require(notices.first { $0.name == "a-bundled" })
        #expect(bundled.version.isEmpty)
        #expect(bundled.body.contains("Part of a-crate."))
        #expect(bundled.links.first?.url.absoluteString == "https://example.org/build")
        let supplemental = try #require(notices.first { $0.name == "extra-crate" })
        #expect(supplemental.licenses.isEmpty)
        #expect(supplemental.body == "LICENSE-extra\n\nextra terms")
    }

    @Test func readsComponentsOnlyWithoutAMozillaSection() throws {
        let notices = try LicenseNotice.read(Self.componentsOnly)
        #expect(notices.map(\.name) == ["Widget"])
        #expect(notices.first?.version == "1.0")
        #expect(notices.first?.body == "  Keep my indentation.\n\n---")
    }

    @Test func readsAComponentsOnlyFileWithNothingToList() throws {
        #expect(try LicenseNotice.read("# Third-party notices for Example\n\nNotices follow.\n\n## Other components\n\n").isEmpty)
    }

    @Test func readsEmptyRustAndMozillaSectionsWhenTheStandardLibraryIsPresent() throws {
        let notices = try LicenseNotice.read("""
        # Third-party notices for Fixture

        An introduction not tied to either known version.

        ## Rust libraries

        None.

        ## Rust standard library (Rust 1.99.0)

        ### In-tree files and directories

        - . — MIT

        <a id="license-text-1"></a>

        ```
        MIT text
        ```

        ### Out-of-tree crates

        - [transitive](https://example.org) 1.0.0 — MIT

        [License text](#license-text-1)

        ## Source code of parts under the Mozilla Public License

        None.

        ## Other components

        None.

        """)
        #expect(notices.map(\.name) == ["Rust standard library"])
        #expect(notices.first?.licenses == ["MIT"])
    }

    struct Corruption: Sendable, CustomStringConvertible {
        let description: String
        let from: String
        let to: String

        init(_ description: String, _ from: String, _ to: String) {
            self.description = description
            self.from = from
            self.to = to
        }
    }

    @Test(arguments: [
        Corruption("missing section", "## Other components", "## Unexpected"),
        Corruption("incomplete document", "\n## Other components", "\n##"),
        Corruption("missing text", "[License text](#license-text-2)", ""),
        Corruption("dangling text reference", "[License text](#license-text-2)", "[License text](#license-text-99)"),
        Corruption("duplicate anchor", "id=\"license-text-2\"", "id=\"license-text-1\""),
        Corruption("broken anchor markup", "id=\"license-text-1\"></a>", "id=\"license-text-1\">"),
        Corruption("empty text block", "  MIT terms", "  "),
        Corruption("broken fence", "\nApache notice\n```", "\nApache notice\n``"),
        Corruption("bad Rust version", "1.0.0: NOTICE.txt", "not-a-version: NOTICE.txt"),
        Corruption("broken linked name", "[Zed](", "[Zed("),
        Corruption("bad source address", "https://example.org/zed", "file:///zed"),
        Corruption("unassigned Mozilla source", "[other 1.0]", "[absent 1.0]"),
        Corruption("section out of order", "### In-tree files and directories", "### Out-of-tree crates"),
        Corruption("missing Apache filename", "1.0.0: NOTICE.txt", "1.0.0"),
        Corruption("missing component license", "1.0 — MPL-2.0", "1.0 — "),
        Corruption("unrecognized note", "  Part of a-crate.", "  Unknown text."),
        Corruption("malformed note link", "[here](https://example.org/declared)", "[here](ftp://example.org/declared)"),
        Corruption("unexpected trailing content", "  Build terms\n```", "  Build terms\n```\n\nUnknown tail"),
    ])
    func rejectsTheWholeFileWhenOnePartIsBroken(_ corruption: Corruption) {
        let broken = Self.full.replacingOccurrences(of: corruption.from, with: corruption.to)
        #expect(broken != Self.full)
        #expect(throws: (any Error).self) { try LicenseNotice.read(broken) }
    }

    static let componentsOnly = """
    # Third-party notices for Example

    This sentence can vary.

    ## Other components

    - [Widget](https://example.org) 1.0 — MIT

    <a id="license-text-1"></a>

    ```
      Keep my indentation.

    ---
    ```

    """

    private static let full = #"""
    # Third-party notices for Example

    This sentence can vary.

    ## Rust libraries

    ### MIT

    - [A\[ct\]](https://example.org/act) 1.0.0
      This package has no license file. The standard text is shown.
      Copyright holders: A \<person@example.org\>.

    <a id="license-text-1"></a>

    ```
      MIT terms
    ```

    ### Unicode-3.0

    - [A\[ct\]](https://example.org/act) 1.0.0
      This package has no such license file. The text comes from the [repository](https://example.org/shared), commit 1234, LICENSE.

    <a id="license-text-2"></a>

    ```
    extra terms
    ```

    ### MIT OR Apache-2.0

    - [Zed](https://example.org/zed) 0.3.0+build

    LICENSE\_A

    <a id="license-text-3"></a>

    ````
    first
    ```
    second
    ````

    LICENSE\_B

    [License text](#license-text-2)

    ### Further license files in these packages

    - [A\[ct\]](https://example.org/act) 1.0.0: LICENSE\_Addendum

    [License text](#license-text-2)

    - [extra-crate](https://example.org/extra) 1.0.0: LICENSE-extra

    [License text](#license-text-2)

    ### Apache notices

    - [A\[ct\]](https://example.org/act) 1.0.0: NOTICE.txt

    ```
    Apache notice
    ```

    ## Rust standard library (Rust 1.99.0-nightly)

    ### In-tree files and directories

    - core — MIT
      Copyright: Someone.

    [License text](#license-text-1)

    [License text](#license-text-2)

    ### Out-of-tree crates

    - [internal](https://example.org/internal) 2.0.0 — MPL-2.0
      Authors: A Person
      [Source code for this version](https://example.org/internal/source).

    [License text](#license-text-4)

    ## Source code of parts under the Mozilla Public License

    - [internal 2.0.0](https://example.org/internal/source)
    - [other 1.0](https://example.org/other/source)

    ## Other components

    - [other](https://example.org/other%28src%29) 1.0 — MPL-2.0
      The source has no license file. It declares its license [here](https://example.org/declared). The standard text is shown.
      Copyright holders: the authors of other, [project](https://example.org/other%28src%29).

    <a id="license-text-4"></a>

    ```
    other license
    ```

    - [a-bundled](https://example.org/bundled) — LGPL-3.0-only
      Part of a-crate.
      The complete source code and build steps of this program are public at https://example.org/build, so anyone can rebuild it with a changed version of source.c.

    <a id="license-text-5"></a>

    ```
      Build terms
    ```

    """#
}
