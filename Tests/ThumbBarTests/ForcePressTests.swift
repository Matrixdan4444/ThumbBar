import XCTest
@testable import ThumbBar

final class ForcePressTests: XCTestCase {
    private var recognizer = ForcePressRecognizer()
    private var actions: [ForceClickAction] = []

    private func frame(_ ms: Int, _ values: [Float], x: Float = 0.5) {
        let points = values.enumerated().map { i, z in
            TouchPoint(id: Int32(i), x: x, y: 0.5, stage: 4, zTotal: z,
                       zDensity: 0, majorAxis: 0, minorAxis: 0, angle: 0)
        }
        if let action = recognizer.process(points, timestamp: Double(ms)/1000, config: GestureConfig()) {
            actions.append(action)
        }
    }

    func testTouchesWithoutClick() {
        frame(0, [0.5,0.5])
        frame(100, [2,2])
        frame(200, [3,3])
        XCTAssertTrue(actions.isEmpty)
    }

    func testLightCopyOnce() {
        frame(0, [0.7,0.7])
        recognizer.begin(fingers: 2)
        frame(25, [0.8,0.8])
        frame(60, [0.8,0.8])
        XCTAssertTrue(actions.isEmpty)
        frame(80, [0.83,0.83])
        frame(110, [0.83,0.83])
        frame(120, [])
        XCTAssertTrue(recognizer.end())
        XCTAssertEqual(actions, [.copy])
    }

    func testPasteWithLightThirdFinger() {
        frame(0, [0.7,0.7,0.2])
        recognizer.begin(fingers: 3)
        frame(25, [0.8,0.8,0.2])
        frame(70, [0.8,0.8,0.2])
        // Долгое удержание и отрыв пальцев до mouseUp не возвращают клик.
        frame(1800, [1.4,1.4,0.5])
        frame(1950, [])
        XCTAssertTrue(recognizer.end())
        XCTAssertFalse(recognizer.end())
        XCTAssertEqual(actions, [.paste])
    }

    func testOrdinaryClickAndSpike() {
        frame(0, [2,2])
        recognizer.begin(fingers: 2)
        frame(60, [2.4,2.4])
        frame(70, [2,2])
        frame(150, [2,2])
        XCTAssertFalse(recognizer.end())
        frame(180, [3,3])
        frame(220, [3,3])
        XCTAssertTrue(actions.isEmpty)
    }

    func testDragAndFingerChangeCancel() {
        for count in [2,3] {
            frame(0, Array(repeating: 1, count: count))
            recognizer.begin(fingers: count)
            frame(20, [1.2,1.2], x: count == 2 ? 0.6 : 0.5)
            frame(60, [1.3,1.3])
            frame(100, [1.3,1.3])
            XCTAssertFalse(recognizer.end())
        }
        XCTAssertTrue(actions.isEmpty)
    }
}
