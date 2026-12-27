import AppKit
import ApplicationServices
import Darwin

/// Приватные функции, загружаемые через dlsym (не ломают сборку, если пропадут в новой macOS).
enum Private {
    private static let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
    private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)

    private static func symbol<T>(_ handle: UnsafeMutableRawPointer?, _ name: String, as _: T.Type) -> T? {
        guard let pointer = dlsym(handle, name) else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }

    typealias AXGetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    static let axGetWindow = symbol(rtldDefault, "_AXUIElementGetWindow", as: AXGetWindowFn.self)

    typealias GetProcessForPIDFn = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    static let getProcessForPID = symbol(rtldDefault, "GetProcessForPID", as: GetProcessForPIDFn.self)

    typealias SetFrontProcessFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError
    static let setFrontProcess = symbol(skyLight, "_SLPSSetFrontProcessWithOptions", as: SetFrontProcessFn.self)

    typealias PostEventRecordFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError
    static let postEventRecord = symbol(skyLight, "SLPSPostEventRecordTo", as: PostEventRecordFn.self)
}

enum AX {
    static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }

    static func bool(_ element: AXUIElement, _ attribute: String) -> Bool? {
        value(element, attribute) as? Bool
    }

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let v = value(element, attribute), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    static func windows(_ app: AXUIElement) -> [AXUIElement] {
        value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
    }

    static func windowID(_ element: AXUIElement) -> CGWindowID? {
        guard let fn = Private.axGetWindow else { return nil }
        var id: CGWindowID = 0
        guard fn(element, &id) == .success, id != 0 else { return nil }
        return id
    }

    static func pid(_ element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return nil }
        return pid
    }

    /// Обычное окно приложения (не панель, не всплывашка).
    static func isNormalWindow(_ element: AXUIElement) -> Bool {
        guard string(element, kAXRoleAttribute) == kAXWindowRole else { return false }
        let subrole = string(element, kAXSubroleAttribute)
        return subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole
    }
}

final class TrackedWindow {
    let id: CGWindowID
    let pid: pid_t
    let element: AXUIElement

    init(id: CGWindowID, pid: pid_t, element: AXUIElement) {
        self.id = id
        self.pid = pid
        self.element = element
    }

    var app: NSRunningApplication? { NSRunningApplication(processIdentifier: pid) }
    var appName: String { app?.localizedName ?? "?" }
    var title: String {
        let t = AX.string(element, kAXTitleAttribute) ?? ""
        return t.isEmpty ? appName : t
    }

    /// Окно существует, не свёрнуто и приложение не скрыто.
    var isUsable: Bool {
        guard AX.string(element, kAXRoleAttribute) != nil else { return false }
        if AX.bool(element, kAXMinimizedAttribute) == true { return false }
        if app?.isHidden == true { return false }
        return true
    }
}

enum WindowFocuser {
    /// Фокусирует конкретное окно. Тот же приём, что в AltTab: обычная активация
    /// из фонового приложения в новых macOS работает ненадёжно.
    @discardableResult
    static func focus(_ window: TrackedWindow) -> Bool {
        guard AX.string(window.element, kAXRoleAttribute) != nil else { return false }
        var psn = ProcessSerialNumber()
        if let getPSN = Private.getProcessForPID,
           let setFront = Private.setFrontProcess,
           getPSN(window.pid, &psn) == noErr {
            _ = setFront(&psn, window.id, 0x200) // kCPSUserGenerated
            makeKeyWindow(&psn, window.id)
        } else {
            window.app?.activate()
        }
        AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
        return true
    }

    private static func makeKeyWindow(_ psn: inout ProcessSerialNumber, _ windowID: CGWindowID) {
        guard let post = Private.postEventRecord else { return }
        var wid = windowID
        for kind: UInt8 in [0x01, 0x02] {
            var bytes = [UInt8](repeating: 0, count: 0xF8)
            bytes[0x04] = 0xF8
            bytes[0x08] = kind
            bytes[0x3A] = 0x10
            withUnsafeBytes(of: &wid) { raw in
                for i in 0..<4 { bytes[0x3C + i] = raw[i] }
            }
            for i in 0..<0x10 { bytes[0x20 + i] = 0xFF }
            bytes.withUnsafeMutableBufferPointer { buffer in
                _ = post(&psn, buffer.baseAddress!)
            }
        }
    }
}

/// Ведёт историю окон в порядке использования (most recently used).
final class WindowTracker {
    private(set) var stack: [TrackedWindow] = []
    /// Пока идёт серия переключений, смены фокуса — наши собственные, их не записываем.
    var suspended = false
    var onChange: (() -> Void)?

    private var observers: [pid_t: AXObserver] = [:]
    private let ownPID = getpid()
    private let maxCount = 60

    func start() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self.observe(app)
            if !self.suspended { self.pushFocusedWindow(of: app.processIdentifier) }
        }
        center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.observe(app)
        }
        center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            if let observer = self.observers.removeValue(forKey: pid) {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
            }
            self.stack.removeAll { $0.pid == pid }
            self.onChange?()
        }

        for app in NSWorkspace.shared.runningApplications {
            observe(app)
        }
        seedFromScreen()
    }

    /// Убеждаемся, что на вершине стека действительно текущее окно.
    func refreshFrontmost() {
        if let app = NSWorkspace.shared.frontmostApplication {
            pushFocusedWindow(of: app.processIdentifier)
        }
    }

    func moveToTop(_ window: TrackedWindow) {
        stack.removeAll { $0.id == window.id }
        stack.insert(window, at: 0)
        onChange?()
    }

    func remove(_ window: TrackedWindow) {
        stack.removeAll { $0.id == window.id }
        onChange?()
    }

    // MARK: - Private

    private func observe(_ app: NSRunningApplication, attempt: Int = 0) {
        let pid = app.processIdentifier
        guard app.activationPolicy == .regular, pid != ownPID, observers[pid] == nil, !app.isTerminated else { return }

        var created: AXObserver?
        guard AXObserverCreate(pid, axCallback, &created) == .success, let observer = created else { return }
        let appElement = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let result = AXObserverAddNotification(observer, appElement, kAXFocusedWindowChangedNotification as CFString, refcon)
        guard result == .success || result == .notificationAlreadyRegistered else {
            // Только что запущенное приложение может ещё не отвечать по AX — повторим.
            if attempt < 5 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                    self?.observe(app, attempt: attempt + 1)
                }
            }
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        observers[pid] = observer
    }

    fileprivate func handle(notification: String, element: AXUIElement) {
        switch notification {
        case kAXFocusedWindowChangedNotification:
            if !suspended { push(element) }
        case kAXUIElementDestroyedNotification:
            let before = stack.count
            stack.removeAll { CFEqual($0.element, element) }
            if stack.count != before { onChange?() }
        default:
            break
        }
    }

    private func pushFocusedWindow(of pid: pid_t) {
        guard pid != ownPID else { return }
        let appElement = AXUIElementCreateApplication(pid)
        if let window = AX.element(appElement, kAXFocusedWindowAttribute) {
            push(window)
        }
    }

    private func push(_ element: AXUIElement) {
        guard let window = makeTracked(element) else { return }
        if let index = stack.firstIndex(where: { $0.id == window.id }) {
            let existing = stack.remove(at: index)
            stack.insert(existing, at: 0)
        } else {
            stack.insert(window, at: 0)
            watchDestruction(window)
            if stack.count > maxCount { stack.removeLast(stack.count - maxCount) }
        }
        onChange?()
    }

    private func makeTracked(_ element: AXUIElement) -> TrackedWindow? {
        guard AX.isNormalWindow(element),
              let id = AX.windowID(element),
              let pid = AX.pid(element), pid != ownPID
        else { return nil }
        return TrackedWindow(id: id, pid: pid, element: element)
    }

    private func watchDestruction(_ window: TrackedWindow) {
        guard let observer = observers[window.pid] else { return }
        AXObserverAddNotification(observer, window.element, kAXUIElementDestroyedNotification as CFString,
                                  Unmanaged.passUnretained(self).toOpaque())
    }

    /// Начальный порядок — порядок окон на экране (спереди назад).
    private func seedFromScreen() {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return }

        var axWindows: [pid_t: [CGWindowID: AXUIElement]] = [:]
        var ordered: [TrackedWindow] = []
        for entry in info {
            guard (entry[kCGWindowLayer as String] as? Int) == 0,
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  let wid = entry[kCGWindowNumber as String] as? CGWindowID,
                  pid != ownPID,
                  NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular
            else { continue }

            if axWindows[pid] == nil {
                var map: [CGWindowID: AXUIElement] = [:]
                for element in AX.windows(AXUIElementCreateApplication(pid)) {
                    if let id = AX.windowID(element) { map[id] = element }
                }
                axWindows[pid] = map
            }
            if let element = axWindows[pid]?[wid], let window = makeTracked(element),
               !ordered.contains(where: { $0.id == window.id }) {
                ordered.append(window)
            }
        }
        stack = ordered
        ordered.forEach(watchDestruction)
        refreshFrontmost()
        onChange?()
    }
}

private let axCallback: AXObserverCallback = { _, element, notification, refcon in
    guard let refcon else { return }
    let tracker = Unmanaged<WindowTracker>.fromOpaque(refcon).takeUnretainedValue()
    tracker.handle(notification: notification as String, element: element)
}
