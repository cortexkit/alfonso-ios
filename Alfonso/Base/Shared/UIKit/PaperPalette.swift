import UIKit

/// The paper-and-ink palette is shared with the share extension.
package enum PaperPalette {
    package static let paper = UIColor(light: rgb(0.969, 0.957, 0.933), dark: rgb(0.106, 0.098, 0.090))
    package static let card = UIColor(light: .white, dark: rgb(0.161, 0.153, 0.141))
    package static let bubble = UIColor(light: rgb(0.929, 0.914, 0.882), dark: rgb(0.200, 0.188, 0.173))
    package static let transcriptCard = UIColor(light: rgb(0.949, 0.9355, 0.9075), dark: rgb(0.153, 0.143, 0.1315))
    package static let hairline = UIColor(light: rgb(0.905, 0.89, 0.86), dark: rgb(0.243, 0.231, 0.216))
    /// The ground of a chat's work box: the page 3% of the way to ink, as
    /// the desktop app's box is.
    package static let sunken = UIColor(light: rgb(0.943, 0.932, 0.908), dark: rgb(0.131, 0.122, 0.114))
    /// A row under a finger: the page 6% of the way to ink.
    package static let hover = UIColor(light: rgb(0.917, 0.906, 0.883), dark: rgb(0.155, 0.147, 0.137))
    package static let ink = UIColor(light: rgb(0.11, 0.106, 0.098), dark: rgb(0.925, 0.910, 0.882))
    package static let inkSoft = UIColor(light: rgb(0.42, 0.40, 0.375), dark: rgb(0.690, 0.667, 0.635))
    package static let inkFaint = UIColor(light: rgb(0.63, 0.61, 0.58), dark: rgb(0.525, 0.506, 0.478))
    package static let amber = UIColor(light: rgb(0.84, 0.50, 0.15), dark: rgb(0.949, 0.639, 0.302))
    package static let amberWash = UIColor(light: rgb(1.0, 0.955, 0.885), dark: rgb(0.212, 0.157, 0.086))
    package static let amberLine = UIColor(light: rgb(0.95, 0.83, 0.64), dark: rgb(0.416, 0.302, 0.149))
    package static let brick = UIColor(light: rgb(0.76, 0.27, 0.22), dark: rgb(0.925, 0.443, 0.380))
    package static let brickWash = UIColor(light: rgb(0.992, 0.918, 0.902), dark: rgb(0.243, 0.133, 0.118))
    package static let brickLine = UIColor(light: rgb(0.937, 0.733, 0.702), dark: rgb(0.470, 0.243, 0.212))
    package static let moss = UIColor(light: rgb(0.40, 0.60, 0.29), dark: rgb(0.52, 0.74, 0.40))
    package static let info = UIColor(light: rgb(0.24, 0.43, 0.62), dark: rgb(0.49, 0.67, 0.86))
    package static let warning = UIColor(light: rgb(0.52, 0.42, 0.05), dark: rgb(0.87, 0.75, 0.36))
    package static let onAmber = UIColor(light: .white, dark: rgb(0.106, 0.098, 0.090))

    private static func rgb(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> UIColor {
        UIColor(red: red, green: green, blue: blue, alpha: 1)
    }
}

extension UIColor {
    /// A colour with one value in the light appearance and another in dark.
    package convenience init(light: UIColor, dark: UIColor) {
        self.init { $0.userInterfaceStyle == .dark ? dark : light }
    }
}
