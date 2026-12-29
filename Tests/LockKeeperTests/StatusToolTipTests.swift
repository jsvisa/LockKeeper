import AppKit
import XCTest
@testable import LockKeeper

final class StatusToolTipTests: XCTestCase {
    private final class RecordingView: NSView {
        var assigned: [String?] = []
        override var toolTip: String? {
            didSet { assigned.append(toolTip) }
        }
    }

    func testClearsStaleToolTipWhenPointerIsElsewhere() {
        let view = RecordingView()
        StatusToolTip.update(view, text: "a", pointerInside: false)
        StatusToolTip.update(view, text: "a", pointerInside: false)
        XCTAssertEqual(view.assigned, [nil, "a", nil, "a"], "unchanged text must still clear a stuck tooltip")
    }

    func testDoesNotResetVisibleToolTipUnderPointer() {
        let view = RecordingView()
        StatusToolTip.update(view, text: "a", pointerInside: true)
        StatusToolTip.update(view, text: "a", pointerInside: true)
        StatusToolTip.update(view, text: "b", pointerInside: true)
        XCTAssertEqual(view.assigned, ["a", "b"])
    }
}
