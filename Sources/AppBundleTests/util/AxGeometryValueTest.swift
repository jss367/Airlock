@testable import AppBundle
import ApplicationServices
import XCTest

/// Another app answers Airlock's request for a window's size or position, and it can answer with anything.
/// A value Airlock can't read must look like a missing one, because crashing would stop window management
/// for every app.
final class AxGeometryValueTest: XCTestCase {
    func testReadsASizeAndAPosition() {
        var size = CGSize(width: 800, height: 600)
        var point = CGPoint(x: 10, y: 20)
        let axSize: AnyObject = AXValueCreate(.cgSize, &size)!
        let axPoint: AnyObject = AXValueCreate(.cgPoint, &point)!
        XCTAssertEqual(axGeometryValue(axSize, .cgSize, CGSize.zero), size)
        XCTAssertEqual(axGeometryValue(axPoint, .cgPoint, CGPoint.zero), point)
    }

    func testAPositionWhereASizeIsExpectedIsMissing() {
        var point = CGPoint(x: 10, y: 20)
        let axPoint: AnyObject = AXValueCreate(.cgPoint, &point)!
        XCTAssertNil(axGeometryValue(axPoint, .cgSize, CGSize.zero))
    }

    func testAValueOfAnotherTypeIsMissing() {
        XCTAssertNil(axGeometryValue("800x600" as NSString, .cgSize, CGSize.zero))
        XCTAssertNil(axGeometryValue(NSNumber(value: 800), .cgPoint, CGPoint.zero))
        XCTAssertNil(axGeometryValue(NSNull(), .cgSize, CGSize.zero))
    }
}
