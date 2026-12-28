import Foundation
import Testing
@testable import Alfonso

enum ComputerPathTestsHelpers {
    static let serverPaths = [
        #"\\server\share\a.txt"#, #"\\server\share"#, "//server/share/a.txt", #"/\server\share\a.txt"#, #"\/server\share\a.txt"#,
        #"\\server/share/a.txt"#, #"\\?\UNC\server\share\a"#, #"\\.\UNC\server\share\a"#, #"\??\UNC\server\share\a"#,
        #"\\?\C:\a"#, #"\\wsl$@server\share\a"#, #"\\wsl.localhost.example\share\a"#, #"\\wsl$\..\a"#, "//wsl$/Ubuntu/a",
    ]
}
