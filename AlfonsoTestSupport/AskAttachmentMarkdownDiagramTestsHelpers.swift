import MermaidKit
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum AskAttachmentMarkdownDiagramTestsHelpers {
    static let rolloutFlow = """
        flowchart LR
          R["Private root key<br/>Cryptomator on iCloud"] -->|"signs only when keys change"| L["List of public keys<br/>and their permitted jobs"]
          L --> C["Computer or phone"]
          P["Root public key<br/>included in the program"] -->|"checks the list"| C
          S["Service signs its own updates"] -->|"checked with the listed key for that job"| C
        """

    static let rolloutSequence = """
        sequenceDiagram
          participant U as You, with the root key
          participant S as CortexKit services
          participant C as Computer
          U->>S: Signed list 2 permits the new model key
          C->>S: Check for updates
          S-->>C: List 2 and a signed model update
          C->>C: Check list 2 with the root public key
          C->>C: Check the update with the listed model key
          Note over C: A model key cannot authorize a software upgrade
        """
}
