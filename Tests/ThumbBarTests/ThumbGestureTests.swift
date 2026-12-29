import XCTest
@testable import ThumbBar

final class ThumbGestureTests: XCTestCase {
    private func pt(_ id: Int32, _ x: Float, _ y: Float, maj: Float = 9.0) -> TouchPoint {
        TouchPoint(id: id, x: x, y: y, stage: 4, zTotal: 1.0,
                   zDensity: 0.5, majorAxis: maj, minorAxis: 7, angle: 0.4)
    }

    // MARK: - ThumbEdgeSwipeRecognizer

    func testThumbSwipeRightAndLeft() {
        var r = ThumbEdgeSwipeRecognizer()
        var cfg = GestureConfig()
        cfg.windowSwipeMode = .thumb
        cfg.zoneHeight = 0.16
        cfg.triggerDistance = 0.08
        cfg.scrubStep = 0.065

        var res = r.process([pt(1, 0.35, 0.03)], timestamp: 0.0, config: cfg)
        XCTAssertNil(res.event)
        XCTAssertEqual(res.cursor, .hold)

        // Вход в скраббер (шаг +1).
        res = r.process([pt(1, 0.44, 0.06)], timestamp: 0.05, config: cfg)
        XCTAssertEqual(res.event, .update(1))
        XCTAssertEqual(res.cursor, .suppress)

        // Быстрый размашистый флик (< 80 мс после входа) не перелетает в шаг 2.
        res = r.process([pt(1, 0.55, 0.10)], timestamp: 0.09, config: cfg)
        XCTAssertNil(res.event)
        XCTAssertEqual(res.cursor, .suppress)

        // Отрыв пальца фиксирует ровно шаг +1.
        res = r.process([], timestamp: 0.12, config: cfg)
        XCTAssertEqual(res.event, .commit(1))
        XCTAssertEqual(res.cursor, .off)

        // Быстрый флик влево → шаг -1 → commit(-1).
        _ = r.process([pt(2, 0.50, 0.09)], timestamp: 0.20, config: cfg)
        res = r.process([pt(2, 0.40, 0.13)], timestamp: 0.25, config: cfg)
        XCTAssertEqual(res.event, .update(-1))
        XCTAssertEqual(res.cursor, .suppress)
        res = r.process([], timestamp: 0.30, config: cfg)
        XCTAssertEqual(res.event, .commit(-1))
        XCTAssertEqual(res.cursor, .off)
    }

    func testThumbScrubberMultiStepHysteresisCancelAndHandoff() {
        var r = ThumbEdgeSwipeRecognizer()
        var cfg = GestureConfig()
        cfg.windowSwipeMode = .thumb
        cfg.zoneHeight = 0.08
        cfg.triggerDistance = 0.075
        cfg.scrubStep = 0.065

        // Старт на x = 0.40 → вход в шаг 1 (0.48, dx = 0.08).
        _ = r.process([pt(1, 0.40, 0.02)], timestamp: 0.00, config: cfg)
        var res = r.process([pt(1, 0.48, 0.02)], timestamp: 0.05, config: cfg)
        XCTAssertEqual(res.event, .update(1))

        // После settle-задержки (0.05 + 0.09 = 0.14) ведём дальше:
        // порог шага 2: 0.075 + 0.065 = 0.140 -> x = 0.545 (dx = 0.145)
        res = r.process([pt(1, 0.545, 0.04)], timestamp: 0.15, config: cfg)
        XCTAssertEqual(res.event, .update(2))

        // Микродрожание назад (dx = 0.132, в пределах гистерезиса 0.015 от 0.140) НЕ сбрасывает обратно на 1!
        res = r.process([pt(1, 0.532, 0.04)], timestamp: 0.18, config: cfg)
        XCTAssertNil(res.event)

        // Шаг 3: 0.075 + 2*0.065 = 0.205 -> x = 0.615 (dx = 0.215)
        res = r.process([pt(1, 0.615, 0.08)], timestamp: 0.24, config: cfg)
        XCTAssertEqual(res.event, .update(3))

        // Передумали — вернулись на 2 (dx = 0.180 < 0.205 - 0.015 = 0.190)
        res = r.process([pt(1, 0.580, 0.06)], timestamp: 0.30, config: cfg)
        XCTAssertEqual(res.event, .update(2))

        // Передача эстафеты: большой палец (id=1) исчез, но указательный (id=2) уже на трекпаде в том же кадре → всё равно commit(2)!
        res = r.process([pt(2, 0.55, 0.55)], timestamp: 0.34, config: cfg)
        XCTAssertEqual(res.event, .commit(2))
        XCTAssertEqual(res.cursor, .off)

        // Новая попытка: вошли в шаг 1 и вернулись в исходную точку (dx < 0.075 * 0.45 = 0.034) → шаг 0 → commit(0) (отмена).
        _ = r.process([], timestamp: 0.40, config: cfg)
        _ = r.process([pt(3, 0.45, 0.02)], timestamp: 0.50, config: cfg)
        res = r.process([pt(3, 0.53, 0.02)], timestamp: 0.55, config: cfg)
        XCTAssertEqual(res.event, .update(1))
        res = r.process([pt(3, 0.47, 0.02)], timestamp: 0.66, config: cfg)
        XCTAssertEqual(res.event, .update(0))
        res = r.process([], timestamp: 0.70, config: cfg)
        XCTAssertEqual(res.event, .commit(0))
    }

    func testThumbVerticalEscapeReleasesCursor() {
        var r = ThumbEdgeSwipeRecognizer()
        var cfg = GestureConfig()
        cfg.windowSwipeMode = .thumb
        cfg.zoneHeight = 0.16

        var res = r.process([pt(1, 0.40, 0.10)], timestamp: 0.0, config: cfg)
        XCTAssertEqual(res.cursor, .hold)

        res = r.process([pt(1, 0.41, 0.26)], timestamp: 0.04, config: cfg)
        XCTAssertNil(res.event)
        XCTAssertEqual(res.cursor, .off)

        res = r.process([pt(1, 0.60, 0.26)], timestamp: 0.08, config: cfg)
        XCTAssertNil(res.event)
        XCTAssertEqual(res.cursor, .off)
    }

    func testNormalPointerEnteringBottomDoesNotFreeze() {
        var r = ThumbEdgeSwipeRecognizer()
        var cfg = GestureConfig()
        cfg.windowSwipeMode = .thumb
        cfg.zoneHeight = 0.16

        var res = r.process([pt(1, 0.50, 0.50)], timestamp: 0.0, config: cfg)
        XCTAssertEqual(res.cursor, .off)

        res = r.process([pt(1, 0.50, 0.10)], timestamp: 0.05, config: cfg)
        XCTAssertEqual(res.cursor, .off)

        res = r.process([pt(1, 0.65, 0.10)], timestamp: 0.10, config: cfg)
        XCTAssertNil(res.event)
        XCTAssertEqual(res.cursor, .off)
    }

    // MARK: - Вариант 1: ThumbClickEvaluator («Большой + клик»)

    func testThumbClickCopyAndPaste() {
        var cfg = GestureConfig()
        cfg.copyPasteMode = .thumbClick
        cfg.zoneHeight = 0.16

        XCTAssertEqual(ThumbClickEvaluator.evaluate(downTouches: [pt(1, 0.35, 0.03), pt(2, 0.50, 0.55)], config: cfg), .copy)
        XCTAssertEqual(ThumbClickEvaluator.evaluate(downTouches: [pt(1, 0.35, 0.03), pt(2, 0.48, 0.58), pt(3, 0.60, 0.55)], config: cfg), .paste)
    }

    func testThumbClickRejectsInvalidLayoutsAndOtherModes() {
        var cfg = GestureConfig()
        cfg.copyPasteMode = .thumbClick
        cfg.zoneHeight = 0.16

        XCTAssertNil(ThumbClickEvaluator.evaluate(downTouches: [pt(1, 0.50, 0.50)], config: cfg))
        XCTAssertNil(ThumbClickEvaluator.evaluate(downTouches: [pt(1, 0.45, 0.50), pt(2, 0.55, 0.50)], config: cfg))
        XCTAssertNil(ThumbClickEvaluator.evaluate(downTouches: [pt(1, 0.40, 0.14), pt(2, 0.48, 0.18)], config: cfg))
        XCTAssertNil(ThumbClickEvaluator.evaluate(downTouches: [pt(1, 0.30, 0.08)], config: cfg))
        cfg.copyPasteMode = .forcePress
        XCTAssertNil(ThumbClickEvaluator.evaluate(downTouches: [pt(1, 0.30, 0.08), pt(2, 0.50, 0.55)], config: cfg))
    }

    // MARK: - Якорный крест: «Сведение» (Copy/Paste) + «Вкладки» (⬅️➡️)

    func testThumbPinchCopyAndSpreadPaste() {
        var r = ThumbPinchRecognizer()
        var cfg = GestureConfig()
        cfg.copyPasteMode = .thumbPinch
        cfg.tabSwitchEnabled = true
        cfg.zoneHeight = 0.16
        cfg.pinchDistance = 0.065

        // Сведение указательного к большому → Copy.
        var res = r.process([pt(1, 0.35, 0.08), pt(2, 0.50, 0.55)], timestamp: 0.0, config: cfg)
        XCTAssertNil(res.action)
        XCTAssertTrue(res.suppressPinch)

        res = r.process([pt(1, 0.36, 0.09), pt(2, 0.44, 0.38)], timestamp: 0.08, config: cfg)
        XCTAssertEqual(res.action, .copyPaste(.copy))
        XCTAssertTrue(res.suppressPinch)

        // Повторно не стреляет, пока палец не оторвётся; зум продолжает подавляться.
        res = r.process([pt(1, 0.36, 0.09), pt(2, 0.40, 0.25)], timestamp: 0.12, config: cfg)
        XCTAssertNil(res.action)
        XCTAssertTrue(res.suppressPinch)

        // Указательный оторвался (большой остался) → сброс.
        res = r.process([pt(1, 0.36, 0.09)], timestamp: 0.20, config: cfg)
        XCTAssertNil(res.action)
        XCTAssertFalse(res.suppressPinch)

        // Разведение указательного от большого → Paste.
        _ = r.process([pt(1, 0.36, 0.09), pt(3, 0.45, 0.35)], timestamp: 0.45, config: cfg)
        res = r.process([pt(1, 0.35, 0.08), pt(3, 0.52, 0.55)], timestamp: 0.55, config: cfg)
        XCTAssertEqual(res.action, .copyPaste(.paste))
        XCTAssertTrue(res.suppressPinch)
    }

    func testThumbAnchorTabSwitchLeftAndRight() {
        var r = ThumbPinchRecognizer()
        var cfg = GestureConfig()
        cfg.copyPasteMode = .thumbPinch
        cfg.tabSwitchEnabled = true
        cfg.zoneHeight = 0.16
        cfg.tabSwipeDistance = 0.065

        // Горизонтальный свайп указательным вправо при большом внизу → следующая вкладка (не Paste!).
        _ = r.process([pt(1, 0.35, 0.03), pt(2, 0.50, 0.55)], timestamp: 0.0, config: cfg)
        var res = r.process([pt(1, 0.35, 0.03), pt(2, 0.59, 0.55)], timestamp: 0.08, config: cfg)
        XCTAssertEqual(res.action, .tab(.next))
        XCTAssertTrue(res.suppressPinch)

        // Указательный оторвался → сброс.
        _ = r.process([pt(1, 0.35, 0.03)], timestamp: 0.16, config: cfg)

        // Горизонтальный свайп влево → предыдущая вкладка (не Copy!).
        _ = r.process([pt(1, 0.35, 0.03), pt(3, 0.55, 0.55)], timestamp: 0.40, config: cfg)
        res = r.process([pt(1, 0.35, 0.03), pt(3, 0.46, 0.55)], timestamp: 0.48, config: cfg)
        XCTAssertEqual(res.action, .tab(.prev))
        XCTAssertTrue(res.suppressPinch)
    }

    func testThumbPinchRejectsParallelScrollAndSidewaysWhenTabsOff() {
        var r = ThumbPinchRecognizer()
        var cfg = GestureConfig()
        cfg.copyPasteMode = .thumbPinch
        cfg.tabSwitchEnabled = false
        cfg.zoneHeight = 0.16
        cfg.pinchDistance = 0.065

        // Параллельный скролл обоими пальцами вверх — отмена.
        _ = r.process([pt(1, 0.35, 0.08), pt(2, 0.50, 0.50)], timestamp: 0.0, config: cfg)
        var res = r.process([pt(1, 0.35, 0.16), pt(2, 0.50, 0.58)], timestamp: 0.06, config: cfg)
        XCTAssertNil(res.action)
        XCTAssertFalse(res.suppressPinch)

        _ = r.process([], timestamp: 0.10, config: cfg)

        // Боковое движение указательного при выключенных вкладках — отмена.
        _ = r.process([pt(1, 0.45, 0.08), pt(2, 0.45, 0.55)], timestamp: 0.20, config: cfg)
        res = r.process([pt(1, 0.45, 0.08), pt(2, 0.55, 0.55)], timestamp: 0.28, config: cfg)
        XCTAssertNil(res.action)
        XCTAssertFalse(res.suppressPinch)
    }

    func testThumbPinchCancelledByClickForTextSelection() {
        var r = ThumbPinchRecognizer()
        var cfg = GestureConfig()
        cfg.copyPasteMode = .thumbPinch
        cfg.zoneHeight = 0.16
        cfg.pinchDistance = 0.065

        _ = r.process([pt(1, 0.35, 0.08), pt(2, 0.50, 0.55)], timestamp: 0.0, config: cfg)
        r.cancelForClick()
        let res = r.process([pt(1, 0.35, 0.08), pt(2, 0.40, 0.25)], timestamp: 0.08, config: cfg)
        XCTAssertNil(res.action)
        XCTAssertFalse(res.suppressPinch)
    }

    // MARK: - Средний клик (3-пальцевый тап и клик)

    func testThreeFingerTapMiddleClickAndSwipeRejection() {
        var r = ThreeFingerTapRecognizer()
        var cfg = GestureConfig()
        cfg.middleClickEnabled = true

        // Быстрый 3-пальцевый тап → срабатывает на отрыве.
        XCTAssertFalse(r.process([pt(1, 0.4, 0.5), pt(2, 0.5, 0.5), pt(3, 0.6, 0.5)], timestamp: 0.0, config: cfg))
        XCTAssertTrue(r.process([], timestamp: 0.09, config: cfg))

        // 3-пальцевый свайп (Spaces) — пальцы сдвинулись > 0.028 → не срабатывает.
        XCTAssertFalse(r.process([pt(4, 0.4, 0.5), pt(5, 0.5, 0.5), pt(6, 0.6, 0.5)], timestamp: 0.40, config: cfg))
        XCTAssertFalse(r.process([pt(4, 0.45, 0.5), pt(5, 0.55, 0.5), pt(6, 0.65, 0.5)], timestamp: 0.45, config: cfg))
        XCTAssertFalse(r.process([], timestamp: 0.50, config: cfg))

        // Физический клик во время касания отменяет тап (чтобы не было двойного клика).
        XCTAssertFalse(r.process([pt(7, 0.4, 0.5), pt(8, 0.5, 0.5), pt(9, 0.6, 0.5)], timestamp: 0.80, config: cfg))
        r.cancelForPhysicalClick()
        XCTAssertFalse(r.process([], timestamp: 0.88, config: cfg))
    }

    func testPhysicalMiddleClickPriority() {
        var cfg = GestureConfig()
        cfg.middleClickEnabled = true
        cfg.copyPasteMode = .thumbPinch

        // Обычный 3-пальцевый клик в центре → Middle Click.
        XCTAssertTrue(MiddleClickEvaluator.shouldHandlePhysicalClick(
            downTouches: [pt(1, 0.4, 0.5), pt(2, 0.5, 0.5), pt(3, 0.6, 0.5)], config: cfg))

        // В режиме Force Press 3-пальцевый клик занят вставкой — Middle Click уступает.
        cfg.copyPasteMode = .forcePress
        XCTAssertFalse(MiddleClickEvaluator.shouldHandlePhysicalClick(
            downTouches: [pt(1, 0.4, 0.5), pt(2, 0.5, 0.5), pt(3, 0.6, 0.5)], config: cfg))

        // В режиме «Большой + клик» при раскладке «большой внизу + 2 сверху» уступает Paste.
        cfg.copyPasteMode = .thumbClick
        XCTAssertFalse(MiddleClickEvaluator.shouldHandlePhysicalClick(
            downTouches: [pt(1, 0.35, 0.03), pt(2, 0.5, 0.55), pt(3, 0.6, 0.55)], config: cfg))
        // Но 3 пальца в центре всё равно дают Middle Click!
        XCTAssertTrue(MiddleClickEvaluator.shouldHandlePhysicalClick(
            downTouches: [pt(1, 0.4, 0.5), pt(2, 0.5, 0.5), pt(3, 0.6, 0.5)], config: cfg))
    }

    // MARK: - Приложения-исключения по каждому жесту

    func testPerGestureExclusionsIsolateOnlyExcludedGesture() {
        var cfg = GestureConfig()
        cfg.windowSwipeMode = .thumb
        cfg.copyPasteMode = .thumbPinch
        cfg.tabSwitchEnabled = true
        cfg.middleClickEnabled = true

        // Исключили только Copy/Paste (например, в Figma), остальные жесты продолжают работать.
        cfg.copyPasteAllowed = false

        var anchor = ThumbPinchRecognizer()
        _ = anchor.process([pt(1, 0.35, 0.03), pt(2, 0.50, 0.55)], timestamp: 0.0, config: cfg)
        // Пинч не срабатывает и отпускает зум:
        let pinchRes = anchor.process([pt(1, 0.35, 0.03), pt(2, 0.44, 0.35)], timestamp: 0.08, config: cfg)
        XCTAssertNil(pinchRes.action)
        XCTAssertFalse(pinchRes.suppressPinch)

        // А вкладки при том же конфиге работают:
        _ = anchor.process([], timestamp: 0.15, config: cfg)
        _ = anchor.process([pt(1, 0.35, 0.03), pt(3, 0.50, 0.55)], timestamp: 0.20, config: cfg)
        let tabRes = anchor.process([pt(1, 0.35, 0.03), pt(3, 0.59, 0.55)], timestamp: 0.28, config: cfg)
        XCTAssertEqual(tabRes.action, .tab(.next))

        // Исключение окон отключает свайп и не замораживает курсор:
        cfg.windowSwitchAllowed = false
        var win = ThumbEdgeSwipeRecognizer()
        let winRes = win.process([pt(1, 0.35, 0.03)], timestamp: 0.0, config: cfg)
        XCTAssertEqual(winRes.cursor, .off)

        // Глобальное отключение окон (тумблер Easy Mode) тоже полностью выключает свайп и не морозит курсор:
        cfg.windowSwitchAllowed = true
        cfg.windowSwitchEnabled = false
        let winDisabledRes = win.process([pt(1, 0.45, 0.03)], timestamp: 0.1, config: cfg)
        XCTAssertEqual(winDisabledRes.cursor, .off)
        XCTAssertNil(winDisabledRes.event)

        // Исключение среднего клика отключает и тап, и физический клик:
        cfg.middleClickAllowed = false
        var mid = ThreeFingerTapRecognizer()
        _ = mid.process([pt(1, 0.4, 0.5), pt(2, 0.5, 0.5), pt(3, 0.6, 0.5)], timestamp: 0.0, config: cfg)
        XCTAssertFalse(mid.process([], timestamp: 0.08, config: cfg))
        XCTAssertFalse(MiddleClickEvaluator.shouldHandlePhysicalClick(
            downTouches: [pt(1, 0.4, 0.5), pt(2, 0.5, 0.5), pt(3, 0.6, 0.5)], config: cfg))
    }

    // MARK: - Защита от ложных срабатываний (home bar, ладонь, сползание, анти-зацеп)

    func testHomeBarWidthAndHeightBounds() {
        var r = ThumbEdgeSwipeRecognizer()
        var cfg = GestureConfig()
        cfg.windowSwipeMode = .thumb
        // Дефолтная полоса по вырезу крышки: height=0.08, width=0.42 -> x ∈ [0.29, 0.71].

        // Точка левее выреза крышки (x=0.20) — игнорируем, курсор не морозим.
        var res = r.process([pt(1, 0.20, 0.02)], timestamp: 0.0, config: cfg)
        XCTAssertEqual(res.cursor, .off)
        res = r.process([pt(1, 0.32, 0.02)], timestamp: 0.06, config: cfg)
        XCTAssertNil(res.event)

        // Выше 8%-й полосы (y=0.11) — игнорируем.
        _ = r.process([], timestamp: 0.10, config: cfg)
        res = r.process([pt(2, 0.50, 0.11)], timestamp: 0.15, config: cfg)
        XCTAssertEqual(res.cursor, .off)
    }

    func testPalmIgnoredAndDoesNotBreakThumbSwipe() {
        var r = ThumbEdgeSwipeRecognizer()
        var cfg = GestureConfig()
        cfg.windowSwipeMode = .thumb
        cfg.zoneHeight = 0.08
        cfg.zoneWidth = 0.64
        cfg.triggerDistance = 0.075

        // Ладонь на правом краю (maj=19) игнорируется и не мешает свайпу большого пальца.
        let palm = pt(99, 0.92, 0.28, maj: 19.0)
        var res = r.process([palm, pt(1, 0.48, 0.02)], timestamp: 0.0, config: cfg)
        XCTAssertEqual(res.cursor, .hold)
        res = r.process([palm, pt(1, 0.57, 0.03)], timestamp: 0.09, config: cfg)
        XCTAssertEqual(res.event, .update(1))
    }

    func testSlowThumbDriftRejectedButRestThenFastFlickAllowed() {
        var r = ThumbEdgeSwipeRecognizer()
        var cfg = GestureConfig()
        cfg.windowSwipeMode = .thumb
        cfg.zoneHeight = 0.08
        cfg.triggerDistance = 0.075

        // Медленное сползание (> 0.35 с от начала сдвига) — отмена.
        _ = r.process([pt(1, 0.45, 0.02)], timestamp: 0.0, config: cfg)
        _ = r.process([pt(1, 0.47, 0.02)], timestamp: 0.05, config: cfg) // сдвиг начался в t=0.05
        var res = r.process([pt(1, 0.54, 0.02)], timestamp: 0.50, config: cfg) // прошло 0.45 с > 0.35 с
        XCTAssertNil(res.event)
        XCTAssertEqual(res.cursor, .off)

        // Сброс: палец спокойно пролежал 2 секунды, затем резкий мах за 0.10 с — срабатывает!
        _ = r.process([], timestamp: 0.60, config: cfg)
        _ = r.process([pt(2, 0.45, 0.02)], timestamp: 1.00, config: cfg)
        _ = r.process([pt(2, 0.452, 0.02)], timestamp: 3.00, config: cfg) // всё ещё неподвижен
        _ = r.process([pt(2, 0.47, 0.02)], timestamp: 3.02, config: cfg)  // старт маха
        res = r.process([pt(2, 0.54, 0.03)], timestamp: 3.12, config: cfg) // +0.10 с → сработало!
        XCTAssertEqual(res.event, .update(1))
    }

    func testThumbBrushWhileMovingCursorDoesNotFirePinchOrTab() {
        var r = ThumbPinchRecognizer()
        var cfg = GestureConfig()
        cfg.copyPasteMode = .thumbPinch
        cfg.tabSwitchEnabled = true
        cfg.zoneHeight = 0.08

        // Указательный уже двигал курсор (0.45 -> 0.55) до того, как большой случайно коснулся кромки.
        _ = r.process([pt(2, 0.45, 0.60)], timestamp: 0.0, config: cfg)
        _ = r.process([pt(2, 0.55, 0.60)], timestamp: 0.06, config: cfg)
        // Большой палец случайно чиркнул по нижней полосе, указательный продолжает движение — отклоняем!
        var res = r.process([pt(1, 0.48, 0.02), pt(2, 0.55, 0.60)], timestamp: 0.08, config: cfg)
        XCTAssertNil(res.action)
        XCTAssertFalse(res.suppressPinch)
        res = r.process([pt(1, 0.48, 0.02), pt(2, 0.66, 0.60)], timestamp: 0.14, config: cfg)
        XCTAssertNil(res.action)
        XCTAssertFalse(res.suppressPinch)
    }

    func testClockResetAfterSleepDoesNotBreakAnchorOrMiddleTap() {
        var anchor = ThumbPinchRecognizer()
        var tap = ThreeFingerTapRecognizer()
        var cfg = GestureConfig()
        cfg.copyPasteMode = .thumbPinch
        cfg.tabSwitchEnabled = true
        cfg.middleClickEnabled = true
        cfg.zoneHeight = 0.08

        // До сна: сработали на высоком аппаратном timestamp = 50_000 с.
        _ = anchor.process([pt(1, 0.50, 0.01), pt(2, 0.55, 0.60)], timestamp: 50_000.00, config: cfg)
        var res = anchor.process([pt(1, 0.50, 0.01), pt(2, 0.55, 0.42)], timestamp: 50_000.08, config: cfg)
        XCTAssertEqual(res.action, .copyPaste(.copy))
        _ = anchor.process([], timestamp: 50_000.16, config: cfg)

        XCTAssertFalse(tap.process([pt(1, 0.4, 0.5), pt(2, 0.5, 0.5), pt(3, 0.6, 0.5)], timestamp: 50_000.00, config: cfg))
        XCTAssertTrue(tap.process([], timestamp: 50_000.08, config: cfg))

        // После сна MTDevice сбросил timestamp к маленькому значению (10.0 с) — все жесты обязаны работать!
        _ = anchor.process([pt(1, 0.50, 0.01), pt(2, 0.55, 0.42)], timestamp: 10.00, config: cfg)
        res = anchor.process([pt(1, 0.50, 0.01), pt(2, 0.55, 0.62)], timestamp: 10.08, config: cfg)
        XCTAssertEqual(res.action, .copyPaste(.paste))
        _ = anchor.process([], timestamp: 10.16, config: cfg)

        _ = anchor.process([pt(1, 0.50, 0.01), pt(3, 0.50, 0.55)], timestamp: 10.40, config: cfg)
        res = anchor.process([pt(1, 0.50, 0.01), pt(3, 0.60, 0.55)], timestamp: 10.48, config: cfg)
        XCTAssertEqual(res.action, .tab(.next))

        XCTAssertFalse(tap.process([pt(4, 0.4, 0.5), pt(5, 0.5, 0.5), pt(6, 0.6, 0.5)], timestamp: 10.00, config: cfg))
        XCTAssertTrue(tap.process([], timestamp: 10.08, config: cfg))
    }

    func testRightHandThumbOutsideNarrowNotchStillTriggersAnchorGestures() {
        var cfg = GestureConfig()
        cfg.windowSwipeMode = .thumb
        cfg.copyPasteMode = .thumbPinch
        cfg.tabSwitchEnabled = true
        cfg.zoneHeight = 0.08
        cfg.zoneWidth = 0.32 // x ∈ [0.34, 0.66] — узкая полоса по вырезу крышки

        // 1-пальцевый свайп окон с x=0.68 по-прежнему игнорируется.
        var win = ThumbEdgeSwipeRecognizer()
        let winRes = win.process([pt(1, 0.68, 0.01)], timestamp: 0.0, config: cfg)
        XCTAssertEqual(winRes.cursor, .off)

        // А 2-пальцевые якорные жесты с большим пальцем правши на x=0.68–0.70 срабатывают.
        var anchor = ThumbPinchRecognizer()
        _ = anchor.process([pt(1, 0.68, 0.01), pt(2, 0.70, 0.62)], timestamp: 0.0, config: cfg)
        var res = anchor.process([pt(1, 0.68, 0.01), pt(2, 0.70, 0.44)], timestamp: 0.08, config: cfg)
        XCTAssertEqual(res.action, .copyPaste(.copy))

        _ = anchor.process([], timestamp: 0.16, config: cfg)
        _ = anchor.process([pt(1, 0.70, 0.01), pt(3, 0.60, 0.55)], timestamp: 0.35, config: cfg)
        res = anchor.process([pt(1, 0.70, 0.01), pt(3, 0.70, 0.55)], timestamp: 0.43, config: cfg)
        XCTAssertEqual(res.action, .tab(.next))

        // Угол ладони (x=0.90) всё ещё вне anchor-зоны.
        _ = anchor.process([], timestamp: 0.50, config: cfg)
        res = anchor.process([pt(1, 0.90, 0.01), pt(4, 0.70, 0.60)], timestamp: 0.60, config: cfg)
        XCTAssertFalse(res.suppressPinch)
    }

    func testPointerMovePauseThenThumbDropStillFiresPinchAndTabs() {
        var r = ThumbPinchRecognizer()
        var cfg = GestureConfig()
        cfg.copyPasteMode = .thumbPinch
        cfg.tabSwitchEnabled = true
        cfg.zoneHeight = 0.08

        // Пользователь подвёл курсор указательным (0.40 -> 0.55), остановился на 160 мс, затем поставил большой и свёл.
        _ = r.process([pt(2, 0.40, 0.60)], timestamp: 0.00, config: cfg)
        _ = r.process([pt(2, 0.55, 0.60)], timestamp: 0.06, config: cfg)
        _ = r.process([pt(2, 0.55, 0.60)], timestamp: 0.14, config: cfg)
        var res = r.process([pt(1, 0.52, 0.01), pt(2, 0.55, 0.60)], timestamp: 0.22, config: cfg)
        XCTAssertTrue(res.suppressPinch)
        res = r.process([pt(1, 0.52, 0.01), pt(2, 0.55, 0.42)], timestamp: 0.30, config: cfg)
        XCTAssertEqual(res.action, .copyPaste(.copy))
    }

    func testRestingBothFingersThenPinchingDoesNotTimeout() {
        var r = ThumbPinchRecognizer()
        var cfg = GestureConfig()
        cfg.copyPasteMode = .thumbPinch
        cfg.zoneHeight = 0.08

        // Пальцы спокойно лежат неподвижно 1.5 секунды, затем резкое сведение за 0.12 с → срабатывает!
        _ = r.process([pt(1, 0.50, 0.01), pt(2, 0.55, 0.60)], timestamp: 0.00, config: cfg)
        _ = r.process([pt(1, 0.50, 0.01), pt(2, 0.55, 0.60)], timestamp: 0.80, config: cfg)
        _ = r.process([pt(1, 0.50, 0.01), pt(2, 0.55, 0.60)], timestamp: 1.50, config: cfg)
        _ = r.process([pt(1, 0.50, 0.01), pt(2, 0.55, 0.56)], timestamp: 1.52, config: cfg) // начало движения
        var res = r.process([pt(1, 0.50, 0.01), pt(2, 0.55, 0.42)], timestamp: 1.62, config: cfg)
        XCTAssertEqual(res.action, .copyPaste(.copy))

        // А вот медленное сползание (> 0.65 с от начала движения) — отменяется.
        _ = r.process([], timestamp: 1.80, config: cfg)
        _ = r.process([pt(1, 0.50, 0.01), pt(3, 0.55, 0.60)], timestamp: 2.00, config: cfg)
        _ = r.process([pt(1, 0.50, 0.01), pt(3, 0.55, 0.56)], timestamp: 2.04, config: cfg)
        res = r.process([pt(1, 0.50, 0.01), pt(3, 0.55, 0.52)], timestamp: 2.80, config: cfg)
        XCTAssertNil(res.action)
        XCTAssertFalse(res.suppressPinch)
    }

    func testThumbPlusTwoFingersUpFiresPasteNewLineEvenWithStaggeredTouch() {
        var r = ThumbPinchRecognizer()
        var cfg = GestureConfig()
        cfg.copyPasteMode = .thumbPinch
        cfg.zoneHeight = 0.08
        cfg.pinchDistance = 0.07

        // 1. Все 3 пальца сразу (большой внизу + 2 пальца сверху) и оба верхних едут вверх → pasteNewLine.
        _ = r.process([pt(1, 0.45, 0.02), pt(2, 0.48, 0.42), pt(3, 0.58, 0.44)], timestamp: 0.00, config: cfg)
        var res = r.process([pt(1, 0.45, 0.02), pt(2, 0.48, 0.62), pt(3, 0.58, 0.64)], timestamp: 0.09, config: cfg)
        XCTAssertEqual(res.action, .copyPaste(.pasteNewLine))
        XCTAssertTrue(res.suppressPinch)

        // Пока оторвался большой палец, а оба верхних ещё на трекпаде — подавление держится (чтобы не проскочил 2-пальцевый скролл).
        res = r.process([pt(2, 0.48, 0.65), pt(3, 0.58, 0.67)], timestamp: 0.12, config: cfg)
        XCTAssertTrue(res.suppressPinch)
        // И пока один верхний ещё касается — тоже.
        res = r.process([pt(2, 0.48, 0.66)], timestamp: 0.14, config: cfg)
        XCTAssertTrue(res.suppressPinch)
        _ = r.process([], timestamp: 0.16, config: cfg)

        // 2. Асинхронная постановка: сначала большой + указательный, через 30 мс добавляется средний → апгрейд и pasteNewLine!
        _ = r.process([pt(1, 0.45, 0.02), pt(4, 0.48, 0.42)], timestamp: 0.40, config: cfg)
        res = r.process([pt(1, 0.45, 0.02), pt(4, 0.48, 0.43), pt(5, 0.58, 0.44)], timestamp: 0.43, config: cfg)
        XCTAssertNil(res.action)
        XCTAssertTrue(res.suppressPinch)
        res = r.process([pt(1, 0.45, 0.02), pt(4, 0.48, 0.63), pt(5, 0.58, 0.64)], timestamp: 0.52, config: cfg)
        XCTAssertEqual(res.action, .copyPaste(.pasteNewLine))
    }

    func testThreeFingerParallelSwipeUpAndTwoFingerDownDoNotFirePasteNewLine() {
        var r = ThumbPinchRecognizer()
        var cfg = GestureConfig()
        cfg.copyPasteMode = .thumbPinch
        cfg.zoneHeight = 0.08
        cfg.pinchDistance = 0.07

        // 1. Все 3 пальца вместе едут вверх (Mission Control) → reject, не pasteNewLine.
        _ = r.process([pt(1, 0.45, 0.02), pt(2, 0.48, 0.42), pt(3, 0.58, 0.44)], timestamp: 0.00, config: cfg)
        var res = r.process([pt(1, 0.45, 0.22), pt(2, 0.48, 0.62), pt(3, 0.58, 0.64)], timestamp: 0.08, config: cfg)
        XCTAssertNil(res.action)
        XCTAssertFalse(res.suppressPinch)

        // 2. Большой на месте, 2 верхних пальца едут ВНИЗ к большому → не срабатывает pasteNewLine (и не copy).
        _ = r.process([], timestamp: 0.20, config: cfg)
        _ = r.process([pt(1, 0.45, 0.02), pt(4, 0.48, 0.62), pt(5, 0.58, 0.64)], timestamp: 0.30, config: cfg)
        res = r.process([pt(1, 0.45, 0.02), pt(4, 0.48, 0.42), pt(5, 0.58, 0.44)], timestamp: 0.39, config: cfg)
        XCTAssertNil(res.action)
        XCTAssertFalse(res.suppressPinch)
    }
}
