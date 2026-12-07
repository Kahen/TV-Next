import AVKit
import XCTest
@testable import TVNext

final class NativePictureFitTests: XCTestCase {
    func testOriginalTVModesMapToAVKitGravity() {
        XCTAssertEqual(NativePictureFit.fit.gravity, .resizeAspect)
        XCTAssertEqual(NativePictureFit.stretch.gravity, .resize)
        XCTAssertEqual(NativePictureFit.crop.gravity, .resizeAspectFill)
        XCTAssertEqual(NativePictureFit.fit.next.next.next, .fit)
    }
}
