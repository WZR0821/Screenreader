import Foundation

/// 2.4: the dictionary's own text size, as a number of Dynamic Type steps
/// above (or one below) the size the system is set to. 0 is the system's size,
/// so nothing changes until the user asks; every page of 词典 grows together.
enum DictionaryTextStep {
    static let range = -1...4
    static let standard = 0
    /// Dynamic Type has twelve sizes, from extra small (0) to the largest
    /// accessibility size (11). Large (3) is the system's default.
    static let sizeCount = 12
    static let systemDefault = 3

    static func clamped(_ step: Int) -> Int { min(max(step, range.lowerBound), range.upperBound) }

    /// The Dynamic Type size (0...11) the dictionary uses when the system is
    /// at `system` and the user chose `step`.
    static func size(system: Int, step: Int) -> Int {
        min(max(min(max(system, 0), sizeCount - 1) + clamped(step), 0), sizeCount - 1)
    }

    static let titles = ["小", "标准", "大", "较大", "很大", "特大"]

    static func title(_ step: Int) -> String { titles[clamped(step) - range.lowerBound] }

    /// The body text's size in points at each Dynamic Type size, as Apple
    /// publishes it (for a hint in the settings).
    static let bodyPoints: [Double] = [14, 15, 16, 17, 19, 21, 23, 28, 33, 40, 47, 53]
}
