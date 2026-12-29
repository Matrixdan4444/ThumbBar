import AppKit
import CoreGraphics
import Foundation
import os

enum ForceClickAction: String {
    case copy
    case paste
    case pasteNewLine
}

/// Отправляет синтетические сочетания клавиш (Copy/Paste, переключение вкладок) и средний клик,
/// помечая свои события, чтобы собственный EventTap пропускал их без повторной обработки.
enum ShortcutSender {
    static let marker: Int64 = 0x54484D42 // "THMB"

    static func send(_ action: ForceClickAction) {
        // Виртуальные коды ANSI: C = 8, V = 9, Return = 36 (работают независимо от раскладки).
        switch action {
        case .copy:
            postKey(8, flags: .maskCommand)
        case .paste:
            postKey(9, flags: .maskCommand)
        case .pasteNewLine:
            postKey(36, flags: .maskShift)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) {
                postKey(9, flags: .maskCommand)
            }
        }
    }

    /// Переключает вкладку с учётом активного приложения (независимо от русской/английской раскладки).
    static func sendTab(_ direction: TabDirection, bundleID: String?) {
        let id = bundleID ?? ""
        // 1. Arc: вертикальные вкладки (Cmd+Option+Up / Down).
        if id == "company.thebrowser.Browser" {
            postKey(direction == .next ? 125 : 126, flags: [.maskCommand, .maskAlternate])
            return
        }
        // 2. Редакторы кода и Figma: Cmd+Option+Left / Right (мгновенно, без всплывающего списка).
        let cmdOptArrows: Set<String> = [
            "com.microsoft.VSCode",
            "com.microsoft.VSCodeInsiders",
            "com.todesktop.230313mzl4w4u92", // Cursor
            "com.exafunction.windsurf",
            "com.google.antigravity",
            "dev.zed.Zed",
            "com.sublimetext.4",
            "com.figma.Desktop",
        ]
        if cmdOptArrows.contains(id) {
            postKey(direction == .next ? 124 : 123, flags: [.maskCommand, .maskAlternate])
            return
        }
        // 3. JetBrains IDE: Ctrl+Left / Right.
        if id.hasPrefix("com.jetbrains.") {
            postKey(direction == .next ? 124 : 123, flags: .maskControl)
            return
        }
        // 4. По умолчанию (Chrome, Safari, Brave, Edge, Firefox, Finder, Terminal, iTerm2, Ghostty, Preview…):
        // Ctrl+Tab / Ctrl+Shift+Tab — работает на любой раскладке (EN/RU).
        let flags: CGEventFlags = direction == .next ? .maskControl : [.maskControl, .maskShift]
        postKey(48, flags: flags) // 48 = kVK_Tab
    }

    /// Отправляет средний клик (Middle Mouse Button) в текущей позиции курсора.
    static func sendMiddleClick() {
        guard let loc = CGEvent(source: nil)?.location else { return }
        let source = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(mouseEventSource: source, mouseType: .otherMouseDown, mouseCursorPosition: loc, mouseButton: .center),
              let up = CGEvent(mouseEventSource: source, mouseType: .otherMouseUp, mouseCursorPosition: loc, mouseButton: .center)
        else { return }
        down.setIntegerValueField(.mouseEventButtonNumber, value: 2)
        up.setIntegerValueField(.mouseEventButtonNumber, value: 2)
        down.setIntegerValueField(.eventSourceUserData, value: marker)
        up.setIntegerValueField(.eventSourceUserData, value: marker)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    static func repost(_ event: CGEvent) {
        guard let copy = event.copy() else { return }
        copy.setIntegerValueField(.eventSourceUserData, value: marker)
        copy.post(tap: .cgSessionEventTap)
    }

    private static func postKey(_ keyCode: CGKeyCode, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else { return }
        down.flags = flags
        up.flags = flags
        down.setIntegerValueField(.eventSourceUserData, value: marker)
        up.setIntegerValueField(.eventSourceUserData, value: marker)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}

/// Глобальный перехватчик событий:
/// - глотает прокрутку во время 2-пальцевого жеста нижнего края;
/// - придерживает курсор (mouseMoved) во время 1-пальцевого свайпа большим пальцем и якорных жестов;
/// - в режиме «Большой + клик» глотает физический клик (Down/Dragged/Up) и вызывает Copy / Paste;
/// - в режиме «Сведение» / «Вкладки» блокирует системный pinch-to-zoom (magnify/gesture) и прокрутку;
/// - в режиме «Средний клик» перехватывает 3-пальцевый физический клик и шлёт Middle Click;
/// - в режиме Force Press откладывает клики 2/3 пальцами до решения по дожиму.
final class EventTap {
    private var tap: CFMachPort?
    private let mode = OSAllocatedUnfairLock(initialState: SuppressMode.off)
    private let cursorMode = OSAllocatedUnfairLock(initialState: CursorSuppressMode.off)
    private let pinchActive = OSAllocatedUnfairLock(initialState: false)
    private let pinchTailUntil = OSAllocatedUnfairLock(initialState: 0.0)
    private let lookUpSuppressUntil = OSAllocatedUnfairLock(initialState: 0.0)
    private let pipeline = TouchPipeline.shared

    private var lastKnownCursor: CGPoint?
    private var cursorAnchor: CGPoint?
    private var suppressingPinchScroll = false
    private var swallowedLeft = false
    private var swallowedRight = false
    private var deferredLeftDown: CGEvent?
    private var rightPaste = false
    private var loggedGesture = false
    private var deferredRightDown: CGEvent?

    /// Вызывается на главном потоке при клике или нажатии клавиши.
    var onUserInput: (() -> Void)?
    /// Вызывается на главном потоке при срабатывании «Большой + клик».
    var onThumbClick: ((ForceClickAction) -> Void)?
    /// Вызывается на главном потоке при 3-пальцевом физическом среднем клике.
    var onPhysicalMiddleClick: (() -> Void)?

    var isRunning: Bool { tap != nil }

    func ensureEnabled() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: true)
        }
    }

    /// Потокобезопасно, вызывается из потока мультитача.
    func setMode(_ newMode: SuppressMode) {
        mode.withLock { $0 = newMode }
    }

    /// Потокобезопасно: управляет заморозкой курсора при свайпе большим пальцем по нижней кромке.
    func setCursorMode(_ newMode: CursorSuppressMode) {
        cursorMode.withLock { $0 = newMode }
    }

    /// Потокобезопасно: блокирует pinch-to-zoom и курсор во время якорных жестов («Сведение» / «Вкладки»).
    func setPinchSuppress(_ active: Bool) {
        pinchActive.withLock { $0 = active }
    }

    /// Потокобезопасно: доглушает хвост magnify/scroll/курсора после срабатывания якорного жеста.
    func extendPinchTail(for duration: TimeInterval) {
        let until = CFAbsoluteTimeGetCurrent() + duration
        pinchTailUntil.withLock { $0 = max($0, until) }
    }

    /// Потокобезопасно: глушит системный Look Up на короткое окно после 3-пальцевого среднего клика.
    func suppressLookUp(for duration: TimeInterval) {
        let until = CFAbsoluteTimeGetCurrent() + duration
        lookUpSuppressUntil.withLock { $0 = max($0, until) }
    }

    func start() -> Bool {
        if tap != nil { return true }
        let types: [CGEventType] = [
            .scrollWheel,
            .mouseMoved,
            .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown,
            .rightMouseUp,
            .rightMouseDragged,
            .otherMouseDown,
            .keyDown,
        ]
        let gestures: NSEvent.EventTypeMask = [.pressure, .gesture, .magnify, .beginGesture, .endGesture]
        let mask = types.reduce(CGEventMask(gestures.rawValue)) { $0 | (CGEventMask(1) << $1.rawValue) }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: eventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }

        // Наши собственные переотправленные события всегда пропускаем.
        if event.getIntegerValueField(.eventSourceUserData) == ShortcutSender.marker {
            return Unmanaged.passUnretained(event)
        }

        let raw = type.rawValue
        let isGestureEvent =
            raw == NSEvent.EventType.pressure.rawValue ||
            raw == NSEvent.EventType.gesture.rawValue ||
            raw == NSEvent.EventType.magnify.rawValue ||
            raw == NSEvent.EventType.beginGesture.rawValue ||
            raw == NSEvent.EventType.endGesture.rawValue

        if isGestureEvent {
            if shouldSuppressPinch() {
                return nil
            }
            if (raw == NSEvent.EventType.pressure.rawValue || raw == NSEvent.EventType.gesture.rawValue) &&
                CFAbsoluteTimeGetCurrent() < lookUpSuppressUntil.withLock({ $0 }) {
                return nil
            }
            // Режим Force Press (3 пальца): блокируем словарь/лупу во время удержания вставки.
            if raw == NSEvent.EventType.pressure.rawValue || raw == NSEvent.EventType.gesture.rawValue {
                if deferredLeftDown != nil || (deferredRightDown != nil && rightPaste) {
                    if !loggedGesture {
                        loggedGesture = true
                        ThumbBarLog.shared.log("EV", "paste gesture blocked type=\(raw)")
                    }
                    return nil
                }
            }
            return Unmanaged.passUnretained(event)
        }

        switch type {
        case .mouseMoved:
            return handleMouseMoved(event)

        case .scrollWheel:
            let scrollPhase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
            let momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
            if shouldSuppressPinch() {
                suppressingPinchScroll = true
                return nil
            }
            if suppressingPinchScroll {
                // Фазы CGEvent: Began = 1, MayBegin = 128 — новый осознанный скролл сразу пропускаем.
                if scrollPhase == 1 || scrollPhase == 128 {
                    suppressingPinchScroll = false
                } else if momentum != 0 || scrollPhase != 0 {
                    // Глушим остаточный хвост/инерцию скролла после 2-пальцевой вставки.
                    return nil
                } else {
                    suppressingPinchScroll = false
                }
            }
            return handleScroll(event)

        case .rightMouseDown:
            lastKnownCursor = event.location
            onUserInput?()
            pipeline.cancelMiddleTapForClick()

            // 1. «Большой + клик».
            if Settings.shared.isThumbClickActive,
               let action = pipeline.evaluateThumbClick() {
                swallowedRight = true
                ThumbBarLog.shared.log("EV", "thumbClick rightMouseDown SWALLOW -> \(action.rawValue)")
                onThumbClick?(action)
                return nil
            }
            // 2. 3-пальцевый физический средний клик.
            if Settings.shared.isMiddleClickActive,
               pipeline.evaluatePhysicalMiddleClick() {
                swallowedRight = true
                suppressLookUp(for: 0.15)
                onPhysicalMiddleClick?()
                return nil
            }
            // 3. Откат на Force Press.
            let fingers = TouchPipeline.shared.currentFingerCount
            if Settings.shared.isForceClickEnabled && (2...3).contains(fingers) && deferredLeftDown == nil {
                rightPaste = fingers == 3
                loggedGesture = false
                deferredRightDown = event.copy()
                pipeline.beginPress(fingers: fingers)
                ThumbBarLog.shared.log("EV", "rightMouseDown DEFER fingers=\(fingers)")
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .rightMouseDragged:
            lastKnownCursor = event.location
            if swallowedRight { return nil }
            if let down = deferredRightDown {
                let distance = hypot(event.location.x - down.location.x, event.location.y - down.location.y)
                guard distance >= 8, pipeline.cancelForDrag() else { return nil }
                deferredRightDown = nil
                ThumbBarLog.shared.log("EV", "rightMouseDragged REPOST deferred down")
                ShortcutSender.repost(down)
            }
            return Unmanaged.passUnretained(event)

        case .rightMouseUp:
            lastKnownCursor = event.location
            if swallowedRight {
                swallowedRight = false
                return nil
            }
            if deferredRightDown != nil && pipeline.endPress() {
                deferredRightDown = nil
                ThumbBarLog.shared.log("EV", "rightMouseUp SUPPRESSED")
                return nil
            }
            if let down = deferredRightDown {
                deferredRightDown = nil
                ThumbBarLog.shared.log("EV", "rightMouseUp REPOST down+up")
                ShortcutSender.repost(down)
                ShortcutSender.repost(event)
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .leftMouseDown:
            lastKnownCursor = event.location
            onUserInput?()
            pipeline.cancelMiddleTapForClick()

            // В якорных режимах нажатие кнопки мыши (например, начало выделения текста) отменяет жест.
            if Settings.shared.isAnchorGestureActive {
                pipeline.cancelPinchForClick()
                setPinchSuppress(false)
            }
            // 1. «Большой + клик».
            if Settings.shared.isThumbClickActive,
               let action = pipeline.evaluateThumbClick() {
                swallowedLeft = true
                ThumbBarLog.shared.log("EV", "thumbClick leftMouseDown SWALLOW -> \(action.rawValue)")
                onThumbClick?(action)
                return nil
            }
            // 2. 3-пальцевый физический средний клик.
            if Settings.shared.isMiddleClickActive,
               pipeline.evaluatePhysicalMiddleClick() {
                swallowedLeft = true
                suppressLookUp(for: 0.15)
                onPhysicalMiddleClick?()
                return nil
            }
            // 3. Откат на Force Press (3 пальца).
            guard Settings.shared.isForceClickEnabled, pipeline.currentFingerCount == 3,
                  deferredRightDown == nil, let down = event.copy() else {
                return Unmanaged.passUnretained(event)
            }
            loggedGesture = false
            deferredLeftDown = down
            pipeline.beginPress(fingers: 3)
            ThumbBarLog.shared.log("EV", "leftMouseDown DEFER fingers=3")
            return nil

        case .leftMouseDragged:
            lastKnownCursor = event.location
            if swallowedLeft { return nil }
            guard let down = deferredLeftDown else { return Unmanaged.passUnretained(event) }
            let distance = hypot(event.location.x - down.location.x, event.location.y - down.location.y)
            guard distance >= 8, pipeline.cancelForDrag() else { return nil }
            deferredLeftDown = nil
            ShortcutSender.repost(down)
            ShortcutSender.repost(event)
            return nil

        case .leftMouseUp:
            lastKnownCursor = event.location
            if swallowedLeft {
                swallowedLeft = false
                return nil
            }
            guard let down = deferredLeftDown else { return Unmanaged.passUnretained(event) }
            deferredLeftDown = nil
            if pipeline.endPress() {
                ThumbBarLog.shared.log("EV", "leftMouseUp SUPPRESSED paste")
            } else {
                ShortcutSender.repost(down)
                ShortcutSender.repost(event)
                ThumbBarLog.shared.log("EV", "leftMouseUp REPOST click")
            }
            return nil

        default:
            onUserInput?()
            return Unmanaged.passUnretained(event)
        }
    }

    private func shouldSuppressPinch() -> Bool {
        if pinchActive.withLock({ $0 }) { return true }
        return CFAbsoluteTimeGetCurrent() < pinchTailUntil.withLock { $0 }
    }

    private func handleMouseMoved(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        let shouldFreeze = cursorMode.withLock { $0 != .off } || shouldSuppressPinch()
        guard shouldFreeze else {
            cursorAnchor = nil
            lastKnownCursor = event.location
            return Unmanaged.passUnretained(event)
        }
        if cursorAnchor == nil {
            cursorAnchor = lastKnownCursor ?? event.location
        }
        if let anchor = cursorAnchor {
            let dist = hypot(event.location.x - anchor.x, event.location.y - anchor.y)
            if dist > 0.5 {
                CGWarpMouseCursorPosition(anchor)
                CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
            }
        }
        return nil
    }

    private func handleScroll(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        let current = mode.withLock { $0 }
        switch current {
        case .off:
            return Unmanaged.passUnretained(event)
        case .active:
            return nil
        case .tail:
            // Фазы CGEvent: Began = 1, Changed = 2, Ended = 4, Cancelled = 8, MayBegin = 128.
            let phase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
            let momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
            if phase == 1 || phase == 128 {
                mode.withLock { if $0 == .tail { $0 = .off } }
                return Unmanaged.passUnretained(event)
            }
            if momentum != 0 || phase != 0 {
                return nil
            }
            return Unmanaged.passUnretained(event)
        }
    }
}

private let eventTapCallback: CGEventTapCallBack = { _, type, event, refcon in
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<EventTap>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
}
