enum NativeCaptionAppearance {
    static let defaultPercent = 100
    static let range = 50...400
    static let step = 5

    static func boundedPercent(_ value: Int) -> Int {
        min(range.upperBound, max(range.lowerBound, value))
    }

    static func fontScale(_ percent: Int) -> Double {
        Double(boundedPercent(percent)) / 100
    }
}
