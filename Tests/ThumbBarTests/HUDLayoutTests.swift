import AppKit
import XCTest
@testable import ThumbBar

final class HUDLayoutTests: XCTestCase {
    func testGlassStaysCloseAboveBottomDockOn13InchAir() {
        // MacBook Air 13" (1440x900) with visible bottom Dock (~74 pt) and menu bar (25 pt).
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let visible = NSRect(x: 0, y: 74, width: 1440, height: 801)
        let content = CGSize(width: 260, height: 118)

        let panel = HUDLayout.panelFrame(contentSize: content, screenFrame: screen, visibleFrame: visible)
        let glassBottomY = panel.minY + HUDLayout.padY

        XCTAssertEqual(glassBottomY, visible.minY + 14, accuracy: 0.5,
                       "With a visible bottom Dock, the glass bottom should sit 14 pt above visibleFrame.minY, not 64 pt above")
        XCTAssertEqual(panel.midX, visible.midX, accuracy: 1.0)
    }

    func testGlassStaysCloseToBottomEdgeWhenDockHidden() {
        // MacBook Pro 16" (1728x1117) with auto-hidden Dock (visible.minY == screen.minY).
        let screen = NSRect(x: 0, y: 0, width: 1728, height: 1117)
        let visible = NSRect(x: 0, y: 0, width: 1728, height: 1080)
        let content = CGSize(width: 260, height: 118)

        let panel = HUDLayout.panelFrame(contentSize: content, screenFrame: screen, visibleFrame: visible)
        let glassBottomY = panel.minY + HUDLayout.padY

        XCTAssertEqual(glassBottomY, visible.minY + 24, accuracy: 0.5)
    }

    func testLongRussianMessageFitsInsideGuaranteedPillWidth() {
        let ru = "Нет предыдущего окна"
        let en = "No previous window"
        let ruSize = HUDLayout.guaranteedPillSize(for: ru, maxWidth: 1200)
        let enSize = HUDLayout.guaranteedPillSize(for: en, maxWidth: 1200)

        let font = NSFont.systemFont(ofSize: 13.5, weight: .medium)
        let ruTextW = ceil((ru as NSString).size(withAttributes: [.font: font, .kern: -0.15]).width)
        let enTextW = ceil((en as NSString).size(withAttributes: [.font: font, .kern: -0.15]).width)

        // Must have room for text + 26pt icon + 10pt spacing + 25pt horizontal padding.
        XCTAssertGreaterThan(ruSize.width, ruTextW + 61)
        XCTAssertGreaterThan(enSize.width, enTextW + 61)
        XCTAssertGreaterThan(ruSize.width, 190, "Long Russian message must not fall back to a narrow 156pt pill")
    }

    func testMaxVisibleTilesScalesDownOnNarrowDisplays() {
        XCTAssertEqual(HUDLayout.maxVisibleTiles(forVisibleWidth: 1728), 8)
        XCTAssertEqual(HUDLayout.maxVisibleTiles(forVisibleWidth: 1440), 8)
        XCTAssertLessThan(HUDLayout.maxVisibleTiles(forVisibleWidth: 720), 8)
        XCTAssertGreaterThanOrEqual(HUDLayout.maxVisibleTiles(forVisibleWidth: 500), 3)
    }

    func testPanelClampsInsideScreenHorizontally() {
        let screen = NSRect(x: 0, y: 0, width: 640, height: 480)
        let visible = NSRect(x: 0, y: 50, width: 640, height: 405)
        let content = CGSize(width: 600, height: 118)

        let panel = HUDLayout.panelFrame(contentSize: content, screenFrame: screen, visibleFrame: visible)
        let glassLeft = panel.minX + HUDLayout.padX
        let glassRight = glassLeft + content.width

        XCTAssertGreaterThanOrEqual(glassLeft, visible.minX + 12)
        XCTAssertLessThanOrEqual(glassRight, visible.maxX - 12)
    }
}
