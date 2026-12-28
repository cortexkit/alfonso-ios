import Foundation
import Testing
@testable import Alfonso

enum LicenseNoticeReaderTestsHelpers {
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
}
