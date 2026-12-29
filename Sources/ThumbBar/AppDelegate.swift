import AppKit
import os
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private static let openSettingsNotification = Notification.Name("com.daniil.thumbbar.openSettings")

    private struct PendingDebugFrame {
        var touches: [TouchPoint] = []
        var phase: String = "idle"
        var peak2: Float = 0
        var peak3: Float = 0
        var scheduled = false
        var lastPush: CFAbsoluteTime = 0
    }

    private var statusItem: NSStatusItem!
    private let tracker = WindowTracker()
    private lazy var navigator = Navigator(tracker: tracker)
    private let eventTap = EventTap()
    private let debugModel = DebugModel()
    private let liveModel = LiveTouchModel()
    private let debugFrameLock = OSAllocatedUnfairLock(initialState: PendingDebugFrame())
    private var debugWindow: NSWindow?
    private var liveMonitorRequested = false
    private var trustTimer: Timer?
    private var privilegedStarted = false
    private var lastExternalApp: ExcludedApp?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Защита от запуска второго экземпляра: активируем окно уже запущенного ThumbBar и выходим.
        let bundleID = Bundle.main.bundleIdentifier ?? "com.daniil.thumbbar"
        let myPID = ProcessInfo.processInfo.processIdentifier
        let existing = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first { $0.processIdentifier != myPID }
        if existing != nil {
            DistributedNotificationCenter.default().postNotificationName(
                Self.openSettingsNotification,
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
            NSApp.terminate(nil)
            return
        }

        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleExternalOpenSettings),
            name: Self.openSettingsNotification,
            object: nil
        )

        let isFirstLaunch = !Settings.shared.hasLaunchedBefore
        if isFirstLaunch {
            Settings.shared.markLaunched()
            debugModel.showWelcomeBanner = true
        }

        updateActiveApp(NSWorkspace.shared.frontmostApplication)
        let exclCount = Settings.shared.exclusions.values.reduce(0) { $0 + $1.count }
        ThumbBarLog.shared.log("APP", String(format: "launch first=%@ verbose=%@ log=%@ ax=%@ swipe=%@ cp=%@ tabs=%@ mid=%@ zoneH=%.2f zoneW=%.2f excl=%d",
                                            "\(isFirstLaunch)",
                                            "\(Settings.shared.verboseLogging)",
                                            ThumbBarLog.shared.fileURL.path,
                                            "\(AXIsProcessTrusted())",
                                            Settings.shared.windowSwipeMode.rawValue,
                                            Settings.shared.copyPasteMode.rawValue,
                                            "\(Settings.shared.tabSwitchEnabled)",
                                            "\(Settings.shared.middleClickEnabled)",
                                            Settings.shared.zoneHeight,
                                            Settings.shared.zoneWidth,
                                            exclCount))
        setupStatusItem()
        setupTouches()

        let wsCenter = NSWorkspace.shared.notificationCenter
        wsCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.updateActiveApp(app)
        }

        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        if trusted {
            startPrivileged()
        } else {
            trustTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                if AXIsProcessTrusted() { self?.startPrivileged() }
            }
        }

        // При первом запуске или если нет разрешения Accessibility — сразу показываем окно настроек,
        // чтобы новый пользователь не терял иконку в строке меню и сразу видел все 4 жеста.
        if isFirstLaunch || !trusted {
            DispatchQueue.main.async { [weak self] in
                self?.openDebug()
            }
        }

        // После сна мультитач-устройства пересоздаются (и их timestamp сбрасывается) — переподключаемся и сбрасываем распознаватели.
        wsCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                self?.eventTap.ensureEnabled()
                let devices = TouchPipeline.shared.restart()
                self?.debugModel.deviceCount = devices
                self?.debugModel.hasActuator = Haptics.isCustomHardwareAvailable
                self?.debugModel.eventTapRunning = self?.eventTap.isRunning ?? false
                ThumbBarLog.shared.log("APP", "wake restart devices=\(devices) actuator=\(Haptics.isCustomHardwareAvailable) tap=\(self?.eventTap.isRunning ?? false)")
            }
        }
        wsCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            if self?.debugWindow?.isVisible == true { self?.debugModel.refreshRunningApps() }
        }
        wsCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            if self?.debugWindow?.isVisible == true { self?.debugModel.refreshRunningApps() }
        }
    }

    private func updateActiveApp(_ app: NSRunningApplication?) {
        guard let app, let bundleID = app.bundleIdentifier else { return }
        if bundleID != Bundle.main.bundleIdentifier {
            lastExternalApp = ExcludedApp(bundleID: bundleID, name: app.localizedName ?? bundleID)
        }
        Settings.shared.updateFrontmostApp(bundleID: bundleID)
    }

    // MARK: - Setup

    private func setupTouches() {
        let pipeline = TouchPipeline.shared
        pipeline.onSwipe = { [weak self] direction in
            DispatchQueue.main.async { self?.handleSwipe(direction) }
        }
        pipeline.onThumbScrub = { [weak self] event in
            DispatchQueue.main.async { self?.handleThumbScrub(event) }
        }
        pipeline.onMode = { [weak self] mode in
            self?.eventTap.setMode(mode)
        }
        pipeline.onCursorMode = { [weak self] cursorMode in
            self?.eventTap.setCursorMode(cursorMode)
            DispatchQueue.main.async {
                guard let self, self.debugWindow?.isVisible == true else { return }
                let value = cursorMode.rawValue
                if self.liveModel.cursorMode != value {
                    self.liveModel.cursorMode = value
                }
            }
        }
        pipeline.onPinchSuppress = { [weak self] active in
            self?.eventTap.setPinchSuppress(active)
        }
        pipeline.onThumbAnchor = { [weak self] action in
            self?.eventTap.extendPinchTail(for: 0.25)
            switch action {
            case .copyPaste(let cp):
                self?.handleCopyPaste(cp, hapticAlways: true)
            case .tab(let dir):
                self?.handleTabSwitch(dir)
            }
        }
        pipeline.onMiddleClick = { [weak self] in
            self?.eventTap.suppressLookUp(for: 0.15)
            self?.handleMiddleClick()
        }
        pipeline.onForcePress = { [weak self] action in
            self?.handleCopyPaste(action, hapticAlways: false)
        }
        pipeline.onDebugFrame = { [weak self] touches, phaseText in
            guard let self else { return }
            let active = touches.filter { $0.stage == 3 || $0.stage == 4 }
            let strongest = active.map(\.zTotal).sorted(by: >).prefix(2)
            let avgZ: Float = strongest.isEmpty ? 0 : strongest.reduce(0, +) / Float(strongest.count)

            let now = CFAbsoluteTimeGetCurrent()
            let delay: Double? = self.debugFrameLock.withLock { state in
                if touches.isEmpty && state.touches.isEmpty && state.phase == phaseText {
                    return nil
                }
                state.touches = touches
                state.phase = phaseText
                if active.count == 2 && avgZ > state.peak2 { state.peak2 = avgZ }
                if active.count == 3 && avgZ > state.peak3 { state.peak3 = avgZ }
                if state.scheduled { return nil }
                state.scheduled = true
                let elapsed = now - state.lastPush
                // Троттлинг ~33 FPS (30 мс) + мгновенный сброс при пустом кадре, чтобы main-поток не копил очередь.
                if touches.isEmpty || elapsed >= 0.030 {
                    return 0
                }
                return 0.030 - elapsed
            }

            guard let delay else { return }
            let flush: () -> Void = { [weak self] in
                guard let self else { return }
                let snap = self.debugFrameLock.withLock { state -> (touches: [TouchPoint], phase: String, peak2: Float, peak3: Float) in
                    state.scheduled = false
                    state.lastPush = CFAbsoluteTimeGetCurrent()
                    let p2 = state.peak2
                    let p3 = state.peak3
                    state.peak2 = 0
                    state.peak3 = 0
                    return (state.touches, state.phase, p2, p3)
                }
                guard self.debugWindow?.isVisible == true else { return }
                if self.liveModel.touches != snap.touches {
                    self.liveModel.touches = snap.touches
                }
                if self.liveModel.phase != snap.phase {
                    self.liveModel.phase = snap.phase
                }
                if snap.peak2 > self.liveModel.peakZ2 { self.liveModel.peakZ2 = snap.peak2 }
                if snap.peak3 > self.liveModel.peakZ3 { self.liveModel.peakZ3 = snap.peak3 }
            }

            if delay <= 0 {
                DispatchQueue.main.async(execute: flush)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: flush)
            }
        }
        let count = pipeline.start()
        NSLog("ThumbBar: multitouch devices = \(count), actuator = \(Haptics.isCustomHardwareAvailable)")
        ThumbBarLog.shared.log("APP", "mt started devices=\(count) actuator=\(Haptics.isCustomHardwareAvailable)")
    }

    private func startPrivileged() {
        guard !privilegedStarted else { return }
        privilegedStarted = true
        trustTimer?.invalidate()
        trustTimer = nil

        tracker.onChange = { [weak self] in self?.refreshDebugStack() }
        tracker.start()

        eventTap.onUserInput = { [weak self] in
            // Любой клик или клавиша — пользователь «остановился» на окне (если сейчас не ведёт скраббер).
            if self?.navigator.isScrubbing == false {
                self?.navigator.commit()
            }
        }
        eventTap.onThumbClick = { [weak self] action in
            self?.handleCopyPaste(action, hapticAlways: false)
        }
        eventTap.onPhysicalMiddleClick = { [weak self] in
            self?.handleMiddleClick()
        }
        if !eventTap.start() {
            NSLog("ThumbBar: не удалось создать event tap")
            ThumbBarLog.shared.log("APP", "eventTap FAILED")
        } else {
            ThumbBarLog.shared.log("APP", "eventTap started")
        }

        // Если окно настроек уже открыто (например, во время онбординга), сразу снимаем баннер Accessibility.
        debugModel.axTrusted = true
        debugModel.eventTapRunning = eventTap.isRunning
        debugModel.deviceCount = TouchPipeline.shared.deviceCount
        debugModel.hasActuator = Haptics.isCustomHardwareAvailable
        refreshDebugStack()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openDebug()
        return true
    }

    @objc private func handleExternalOpenSettings() {
        DispatchQueue.main.async { [weak self] in
            self?.openDebug()
        }
    }

    private func handleCopyPaste(_ action: ForceClickAction, hapticAlways: Bool) {
        guard privilegedStarted else { return }
        DispatchQueue.main.async { [weak self] in
            self?.debugModel.lastForceClick = action.rawValue
            ThumbBarLog.shared.log("CMD", "send \(action.rawValue) mode=\(Settings.shared.copyPasteMode.rawValue)")
            ShortcutSender.send(action)
            if hapticAlways || (Settings.shared.copyPasteMode == .forcePress && action == .copy) {
                Haptics.play(action == .copy ? .copy : .paste)
            }
            let hudStyle: HUDActionStyle
            switch action {
            case .copy: hudStyle = .copy
            case .paste: hudStyle = .paste
            case .pasteNewLine: hudStyle = .pasteNewLine
            }
            HUD.shared.showAction(hudStyle)
        }
    }

    private func handleTabSwitch(_ direction: TabDirection) {
        guard privilegedStarted else { return }
        DispatchQueue.main.async { [weak self] in
            let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            self?.debugModel.lastForceClick = "tab:\(direction.rawValue)"
            ThumbBarLog.shared.log("CMD", "send tab \(direction.rawValue) app=\(bundleID ?? "?")")
            ShortcutSender.sendTab(direction, bundleID: bundleID)
            Haptics.play(.tab)
            HUD.shared.showAction(direction == .next ? .tabNext : .tabPrev)
        }
    }

    private func handleMiddleClick() {
        guard privilegedStarted else { return }
        DispatchQueue.main.async { [weak self] in
            self?.debugModel.lastForceClick = "middle"
            ThumbBarLog.shared.log("CMD", "send middleClick")
            ShortcutSender.sendMiddleClick()
            Haptics.play(.middleClick)
        }
    }

    private func handleSwipe(_ direction: SwipeDirection) {
        debugModel.lastSwipe = direction.rawValue
        guard privilegedStarted else {
            HUD.shared.showMessage(L10n.t("Нужен доступ в «Универсальном доступе»", "Accessibility permission needed"))
            return
        }
        let invert = Settings.shared.invertDirection
        let back = (direction == .right) != invert
        navigator.step(back ? 1 : -1, reversed: invert)
    }

    private func handleThumbScrub(_ event: ThumbScrubEvent) {
        guard privilegedStarted else {
            if case .update = event {
                HUD.shared.showMessage(L10n.t("Нужен доступ в «Универсальном доступе»", "Accessibility permission needed"))
            }
            return
        }
        let invert = Settings.shared.invertDirection
        let cancelLabel = L10n.t("отмена", "cancel")
        switch event {
        case .update(let step):
            debugModel.lastSwipe = step == 0 ? cancelLabel : (step > 0 ? "+\(step)" : "\(step)")
            navigator.updateScrub(step, reversed: invert)
        case .commit(let step):
            debugModel.lastSwipe = step == 0 ? cancelLabel : (step > 0 ? "→ +\(step)" : "→ \(step)")
            navigator.commitScrub(step, reversed: invert)
        case .cancel:
            navigator.cancelScrub()
        }
    }

    // MARK: - Status menu

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = Self.makeMenuBarIcon()
        statusItem.button?.imagePosition = .imageOnly
        statusItem.button?.setAccessibilityLabel("ThumbBar")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        statusItem.isVisible = Settings.shared.showMenuBarIcon

        NotificationCenter.default.addObserver(
            forName: Settings.menuBarIconChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.statusItem?.isVisible = Settings.shared.showMenuBarIcon
        }
    }

    /// Фирменная 18×18 pt template-иконка (указывающая перчатка Микки + Home Bar снизу).
    /// macOS автоматически перекрашивает её под светлую и тёмную строку меню.
    private static func makeMenuBarIcon() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.saveGState()
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)

            let color = NSColor.black.cgColor
            let p = CGMutablePath()
            p.move(to: CGPoint(x: 6.4, y: 3.9))
            p.addCurve(to: CGPoint(x: 2.2, y: 6.4), control1: CGPoint(x: 4.4, y: 4.2), control2: CGPoint(x: 2.8, y: 5.1))
            p.addCurve(to: CGPoint(x: 3.3, y: 8.6), control1: CGPoint(x: 1.7, y: 7.4), control2: CGPoint(x: 2.2, y: 8.4))
            p.addCurve(to: CGPoint(x: 5.5, y: 7.8), control1: CGPoint(x: 4.2, y: 8.8), control2: CGPoint(x: 5.0, y: 8.2))
            p.addCurve(to: CGPoint(x: 5.4, y: 15.2), control1: CGPoint(x: 5.6, y: 10.2), control2: CGPoint(x: 5.3, y: 13.0))
            p.addCurve(to: CGPoint(x: 8.5, y: 15.2), control1: CGPoint(x: 5.5, y: 16.9), control2: CGPoint(x: 8.4, y: 16.9))
            p.addCurve(to: CGPoint(x: 8.7, y: 11.3), control1: CGPoint(x: 8.6, y: 13.7), control2: CGPoint(x: 8.6, y: 12.4))
            p.addCurve(to: CGPoint(x: 11.8, y: 10.7), control1: CGPoint(x: 9.8, y: 12.1), control2: CGPoint(x: 11.5, y: 11.7))
            p.addCurve(to: CGPoint(x: 14.3, y: 9.1), control1: CGPoint(x: 12.9, y: 11.0), control2: CGPoint(x: 14.1, y: 10.3))
            p.addCurve(to: CGPoint(x: 12.7, y: 3.9), control1: CGPoint(x: 15.2, y: 7.4), control2: CGPoint(x: 14.5, y: 4.6))
            p.addCurve(to: CGPoint(x: 6.4, y: 3.9), control1: CGPoint(x: 10.8, y: 3.4), control2: CGPoint(x: 8.2, y: 3.4))
            p.closeSubpath()

            ctx.saveGState()
            ctx.translateBy(x: 8.55, y: 10.2)
            ctx.rotate(by: 17.0 * .pi / 180.0)
            ctx.scaleBy(x: 0.86, y: 0.85)
            ctx.translateBy(x: -8.6, y: -9.0)

            ctx.setFillColor(color)
            ctx.addPath(p)
            ctx.fillPath()

            ctx.setBlendMode(.clear)
            ctx.setLineCap(.round)
            let sep1 = CGMutablePath()
            sep1.move(to: CGPoint(x: 8.7, y: 11.4))
            sep1.addLine(to: CGPoint(x: 8.9, y: 9.5))
            let sep2 = CGMutablePath()
            sep2.move(to: CGPoint(x: 11.7, y: 10.7))
            sep2.addLine(to: CGPoint(x: 11.6, y: 9.2))
            for s in [sep1, sep2] {
                ctx.addPath(s)
                ctx.setLineWidth(0.95)
                ctx.strokePath()
            }
            let l1 = CGMutablePath()
            l1.move(to: CGPoint(x: 8.7, y: 5.1))
            l1.addLine(to: CGPoint(x: 8.9, y: 7.6))
            let l2 = CGMutablePath()
            l2.move(to: CGPoint(x: 11.2, y: 5.1))
            l2.addLine(to: CGPoint(x: 11.5, y: 7.6))
            for line in [l1, l2] {
                ctx.addPath(line)
                ctx.setLineWidth(1.12)
                ctx.strokePath()
            }
            ctx.restoreGState()

            // Фирменная полоска Home Bar, оптически отцентрированная под ладонью.
            ctx.setBlendMode(.normal)
            ctx.setFillColor(color)
            let barW: CGFloat = 10.6
            let barH: CGFloat = 1.75
            let bar = CGPath(roundedRect: CGRect(x: 9.2 - barW / 2, y: 1.4, width: barW, height: barH),
                             cornerWidth: barH / 2, cornerHeight: barH / 2, transform: nil)
            ctx.addPath(bar)
            ctx.fillPath()

            ctx.endTransparencyLayer()
            ctx.restoreGState()
            return true
        }
        image.isTemplate = true
        return image
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let trusted = AXIsProcessTrusted()
        let devices = TouchPipeline.shared.deviceCount
        let isPro = Settings.shared.interfaceMode == .pro

        if isPro {
            menu.addItem(disabled("ThumbBar · Pro"))
            menu.addItem(disabled(L10n.t("Окна: ", "Windows: ") + (Settings.shared.windowSwitchEnabled ? Settings.shared.windowSwipeMode.title : L10n.t("Выкл", "Off"))))
            menu.addItem(disabled(L10n.t("Копирование: ", "Copy & Paste: ") + Settings.shared.copyPasteMode.title))
            menu.addItem(disabled(L10n.t("Универсальный доступ: ", "Accessibility: ") + (trusted ? L10n.t("есть", "granted") : L10n.t("нет", "missing"))))
            menu.addItem(disabled(L10n.t("Перехват событий: ", "Event Tap: ") + (eventTap.isRunning ? L10n.t("работает", "running") : L10n.t("нет", "stopped"))))
            menu.addItem(disabled(L10n.t("Трекпад: ", "Trackpad: ") + (devices > 0 ? L10n.trackpadConnected(devices) : L10n.t("не найден", "not found"))))
        } else {
            let ok = trusted && eventTap.isRunning && devices > 0
            menu.addItem(disabled(ok
                ? L10n.t("ThumbBar активен", "ThumbBar Active")
                : (!trusted ? L10n.t("ThumbBar — нужен доступ", "ThumbBar — Permission Needed")
                            : L10n.t("ThumbBar — трекпад не найден", "ThumbBar — No Trackpad"))))
        }

        // Быстрая пауза или гранулярные исключения для текущего приложения прямо из меню.
        if let app = currentTargetApp() {
            menu.addItem(.separator())
            let allExcluded = Settings.shared.isAllExcluded(bundleID: app.bundleID)
            if isPro {
                let subItem = NSMenuItem(title: L10n.excludeIn(app.name), action: nil, keyEquivalent: "")
                let sub = NSMenu()
                for kind in GestureKind.allCases {
                    let excluded = Settings.shared.isExcluded(kind, bundleID: app.bundleID)
                    let entry = NSMenuItem(title: kind.title, action: #selector(toggleMenuExclusion(_:)), keyEquivalent: "")
                    entry.target = self
                    entry.state = excluded ? .on : .off
                    entry.representedObject = (kind, app)
                    sub.addItem(entry)
                }
                sub.addItem(.separator())
                let toggleAll = NSMenuItem(title: allExcluded ? L10n.t("Включить все жесты", "Enable All Gestures") : L10n.t("Отключить все жесты", "Disable All Gestures"),
                                           action: #selector(toggleAllMenuExclusions(_:)), keyEquivalent: "")
                toggleAll.target = self
                toggleAll.representedObject = (allExcluded, app)
                sub.addItem(toggleAll)
                subItem.submenu = sub
                menu.addItem(subItem)
            } else {
                let pauseItem = NSMenuItem(title: allExcluded ? L10n.enableIn(app.name) : L10n.disableIn(app.name),
                                           action: #selector(toggleAllMenuExclusions(_:)), keyEquivalent: "")
                pauseItem.target = self
                pauseItem.state = allExcluded ? .on : .off
                pauseItem.representedObject = (allExcluded, app)
                menu.addItem(pauseItem)
            }
        }

        menu.addItem(.separator())
        menu.addItem(item(isPro ? L10n.t("Настройки и отладка…", "Settings & Diagnostics…") : L10n.t("Настройки…", "Settings…"), #selector(openDebug), key: ","))
        if !trusted {
            menu.addItem(item(L10n.t("Открыть «Универсальный доступ»…", "Open Accessibility Settings…"), #selector(openAccessibilitySettings)))
        }
        menu.addItem(.separator())
        menu.addItem(item(L10n.t("Выйти", "Quit ThumbBar"), #selector(quit), key: "q"))
    }

    private func currentTargetApp() -> ExcludedApp? {
        if let front = NSWorkspace.shared.frontmostApplication,
           let id = front.bundleIdentifier,
           id != Bundle.main.bundleIdentifier {
            return ExcludedApp(bundleID: id, name: front.localizedName ?? id)
        }
        return lastExternalApp
    }

    @objc private func toggleMenuExclusion(_ sender: NSMenuItem) {
        guard let (kind, app) = sender.representedObject as? (GestureKind, ExcludedApp) else { return }
        Settings.shared.toggleExclusion(app, for: kind)
    }

    @objc private func toggleAllMenuExclusions(_ sender: NSMenuItem) {
        guard let (allExcluded, app) = sender.representedObject as? (Bool, ExcludedApp) else { return }
        if allExcluded {
            Settings.shared.includeAll(for: app.bundleID)
        } else {
            Settings.shared.excludeAll(for: app)
        }
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func openDebug() {
        if debugWindow == nil {
            let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let initialW = min(530, max(460, visible.width - 40))
            let initialH = min(650, max(460, visible.height - 80))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: initialW, height: initialH),
                                  styleMask: [.titled, .closable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = "ThumbBar"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: DebugView(
                model: debugModel,
                live: liveModel,
                onLiveMonitorChanged: { [weak self] active in
                    guard let self else { return }
                    self.liveMonitorRequested = active
                    let shouldStream = active && (self.debugWindow?.isVisible == true)
                    TouchPipeline.shared.setDebug(shouldStream)
                    if !shouldStream {
                        self.liveModel.touches = []
                    }
                },
                onOpenAccessibility: { [weak self] in
                    self?.openAccessibilitySettings()
                },
                onResetAccessibility: { [weak self] in
                    self?.resetAccessibilityPermission()
                }
            ))
            window.delegate = self
            window.center()
            debugWindow = window
        }
        liveModel.resetPeaks()
        debugModel.resetLastAction()
        debugModel.axTrusted = AXIsProcessTrusted()
        debugModel.eventTapRunning = eventTap.isRunning
        debugModel.deviceCount = TouchPipeline.shared.deviceCount
        debugModel.hasActuator = Haptics.isCustomHardwareAvailable
        debugModel.refreshLaunchAtLogin()
        debugModel.refreshRunningApps()
        refreshDebugStack()
        NSApp.activate()
        debugWindow?.makeKeyAndOrderFront(nil)
        TouchPipeline.shared.setDebug(liveMonitorRequested)
    }

    func windowWillClose(_ notification: Notification) {
        TouchPipeline.shared.setDebug(false)
        liveModel.touches = []
        debugModel.showWelcomeBanner = false
    }

    private func refreshDebugStack() {
        guard debugWindow?.isVisible == true else { return }
        debugModel.stack = tracker.stack.map { "\($0.appName) — \($0.title)" }
    }

    @objc private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Сбрасывает устаревшую TCC-запись (актуально после обновления ad-hoc сборки поверх старой)
    /// и сразу повторно запрашивает разрешение Accessibility у macOS.
    private func resetAccessibilityPermission() {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.daniil.thumbbar"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            proc.arguments = ["reset", "Accessibility", bundleID]
            proc.standardOutput = Pipe()
            proc.standardError = Pipe()
            do {
                try proc.run()
                proc.waitUntilExit()
                ThumbBarLog.shared.log("APP", "tccutil reset Accessibility status=\(proc.terminationStatus)")
            } catch {
                ThumbBarLog.shared.log("APP", "tccutil reset failed: \(error.localizedDescription)")
            }
            DispatchQueue.main.async {
                let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(opts)
                self?.openAccessibilitySettings()
            }
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
