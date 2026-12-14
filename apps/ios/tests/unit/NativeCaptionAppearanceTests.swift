import XCTest
@testable import TVNext

final class NativeCaptionAppearanceTests: XCTestCase {
    func testScaleDefaultsAndBoundsStoredValues() {
        XCTAssertEqual(NativeCaptionAppearance.fontScale(NativeCaptionAppearance.defaultPercent), 1)
        XCTAssertEqual(NativeCaptionAppearance.fontScale(145), 1.45)
        XCTAssertEqual(NativeCaptionAppearance.fontScale(Int.min), 0.5)
        XCTAssertEqual(NativeCaptionAppearance.fontScale(Int.max), 4)
    }
}
