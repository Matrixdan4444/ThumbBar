import AppKit
import Foundation
import os

enum AppInterfaceMode: String, CaseIterable, Sendable {
    case easy
    case pro

    var title: String {
        switch self {
        case .easy: return L10n.t("Простой", "Easy")
        case .pro: return "Pro"
        }
    }
}

enum SimpleHapticLevel: String, CaseIterable, Sendable {
    case off
    case soft
    case normal
    case crisp

    var title: String {
        switch self {
        case .off: return L10n.t("Выкл", "Off")
        case .soft: return L10n.t("Мягкий", "Soft")
        case .normal: return L10n.t("Обычный", "Normal")
        case .crisp: return L10n.t("Чёткий", "Crisp")
        }
    }

    var intensity: Double {
        switch self {
        case .off: return 0.0
        case .soft: return 0.70
        case .normal: return 1.00
        case .crisp: return 1.35
        }
    }
}

enum WindowSwipeMode: String, CaseIterable, Sendable {
    case thumb
    case twoFingers

    var title: String {
        switch self {
        case .thumb: return L10n.t("Большой палец", "Thumb")
        case .twoFingers: return L10n.t("2 пальца", "2 Fingers")
        }
    }
}

enum CopyPasteMode: String, CaseIterable, Sendable {
    case thumbClick
    case thumbPinch
    case forcePress
    case off

    var title: String {
        switch self {
        case .thumbClick: return L10n.t("Большой + клик", "Thumb + Click")
        case .thumbPinch: return L10n.t("Сведение", "Pinch")
        case .forcePress: return "Force Press"
        case .off: return L10n.t("Выкл", "Off")
        }
    }
}

enum GestureKind: String, CaseIterable, Codable, Sendable {
    case windowSwitch
    case copyPaste
    case tabSwitch
    case middleClick

    var title: String {
        switch self {
        case .windowSwitch: return L10n.t("Окна", "Windows")
        case .copyPaste: return L10n.t("Копирование", "Copy & Paste")
        case .tabSwitch: return L10n.t("Вкладки", "Tabs")
        case .middleClick: return L10n.t("Средний клик", "Middle Click")
        }
    }
}

struct ExcludedApp: Codable, Hashable, Identifiable, Sendable {
    let bundleID: String
    let name: String
    var id: String { bundleID }
}

/// Снимок параметров жеста, безопасный для чтения из потока мультитача.
struct GestureConfig: Sendable {
    /// Высота нижней зоны (home bar) в долях высоты трекпада (0 — нижний край).
    var zoneHeight: Float = 0.08
    /// Ширина центральной полосы большого пальца (по ширине выреза крышки MacBook) в долях ширины трекпада.
    var zoneWidth: Float = 0.32
    /// Максимальная ось контакта для пальца (выше — ладонь / ребро кисти).
    var maxFingerMajorAxis: Float = 14.5
    /// Горизонтальный путь (в долях ширины), после которого жест срабатывает.
    var triggerDistance: Float = 0.075
    /// Дополнительный шаг (в долях ширины) для перелистывания следующего окна в скраббере.
    var scrubStep: Float = 0.065
    /// Вертикальный путь, после которого жест считается прокруткой/курсором и отпускается.
    var verticalCancel: Float = 0.05
    /// Отношение высоты трекпада к ширине — чтобы сравнивать dx и dy в одних единицах.
    var aspect: Float = 0.62

    var zoneMinX: Float { (1 - zoneWidth) / 2 }
    var zoneMaxX: Float { (1 + zoneWidth) / 2 }
    /// Горизонтальные границы для 2-пальцевых якорных жестов («Сведение», «Вкладки», «Большой + клик»):
    /// шире узкой полосы выреза крышки (не уже [24%, 76%] и до ±10% от полосы окон в пределах [15%, 85%]),
    /// чтобы большой палец под указательным не отсекался, а углы ладони (<15% / >85%) по-прежнему игнорировались.
    var anchorMinX: Float { max(0.15, min(0.24, zoneMinX - 0.10)) }
    var anchorMaxX: Float { min(0.85, max(0.76, zoneMaxX + 0.10)) }

    /// Узкая центральная полоса (по вырезу крышки) для 1-пальцевого свайпа окон.
    func isInThumbZone(_ t: TouchPoint) -> Bool {
        t.y < zoneHeight && t.x >= zoneMinX && t.x <= zoneMaxX
    }

    /// Нижняя полоса для 2-пальцевых якорных жестов («Сведение», «Вкладки», «Большой + клик»).
    func isInThumbAnchorZone(_ t: TouchPoint) -> Bool {
        t.y < zoneHeight && t.x >= anchorMinX && t.x <= anchorMaxX
    }

    func isPalm(_ t: TouchPoint) -> Bool {
        t.majorAxis > maxFingerMajorAxis
    }
    /// Включено ли переключение окон жестом по нижней кромке.
    var windowSwitchEnabled: Bool = true
    /// Режим переключения окон по нижней кромке.
    var windowSwipeMode: WindowSwipeMode = .thumb
    /// Режим Copy / Paste.
    var copyPasteMode: CopyPasteMode = .thumbClick
    /// Порог изменения расстояния между большим и указательным для режима «Сведение» (в долях ширины).
    var pinchDistance: Float = 0.065
    /// Включено ли переключение вкладок (большой якорем внизу + указательный ⬅️➡️).
    var tabSwitchEnabled: Bool = true
    /// Порог горизонтального свайпа указательного для переключения вкладок (в долях ширины).
    var tabSwipeDistance: Float = 0.065
    /// Включён ли средний клик (3-пальцевый тап/клик).
    var middleClickEnabled: Bool = true
    /// Стиль и сила тактильного отклика Taptic Engine.
    var hapticStyle: HapticStyle = .custom
    var hapticIntensity: Float = 1.0
    /// Разрешены ли жесты в текущем активном приложении (с учётом списка исключений).
    var windowSwitchAllowed: Bool = true
    var copyPasteAllowed: Bool = true
    var tabSwitchAllowed: Bool = true
    var middleClickAllowed: Bool = true
    /// Включён ли Force Press (используется ForcePressRecognizer; по умолчанию true для тестов).
    var forceClickEnabled: Bool = true
    /// Минимальный прирост zTotal после щелчка (для режима Force Press).
    var copyThreshold: Float = 0.12
    var pasteThreshold: Float = 0.095

    func threshold(for fingers: Int) -> Float {
        fingers == 3 ? pasteThreshold : copyThreshold
    }
}

final class Settings: ObservableObject {
    static let shared = Settings()

    private let defaults = UserDefaults.standard
    private let lock = OSAllocatedUnfairLock(initialState: GestureConfig())
    private var frontmostBundleID: String = ""

    @Published var language: AppLanguage {
        didSet {
            defaults.set(language.rawValue, forKey: "appLanguage")
            L10n.setLanguage(language)
        }
    }
    @Published var interfaceMode: AppInterfaceMode { didSet { save(interfaceMode.rawValue, "interfaceMode") } }
    @Published var windowSwitchEnabled: Bool { didSet { save(windowSwitchEnabled, "windowSwitchEnabled") } }
    @Published var zoneHeight: Double { didSet { save(zoneHeight, "thumbZoneHeight") } }
    @Published var zoneWidth: Double { didSet { save(zoneWidth, "thumbZoneWidth") } }
    @Published var triggerDistance: Double { didSet { save(triggerDistance, "triggerDistance") } }
    @Published var scrubStep: Double { didSet { save(scrubStep, "scrubStep") } }
    /// Через сколько секунд после последнего свайпа выбранное окно становится «текущим».
    @Published var commitDelay: Double { didSet { save(commitDelay, "commitDelay") } }
    /// false: свайп вправо — предыдущее окно (как в iOS).
    @Published var invertDirection: Bool { didSet { save(invertDirection, "invertDirection") } }
    @Published var windowSwipeMode: WindowSwipeMode { didSet { save(windowSwipeMode.rawValue, "windowSwipeMode") } }
    @Published var copyPasteMode: CopyPasteMode {
        didSet {
            if copyPasteMode != .off {
                defaults.set(copyPasteMode.rawValue, forKey: "lastActiveCopyPasteMode")
            }
            save(copyPasteMode.rawValue, "copyPasteMode")
        }
    }
    /// Порог сведения/разведения указательного к большому (для режима thumbPinch).
    @Published var pinchDistance: Double { didSet { save(pinchDistance, "pinchDistance") } }
    /// Переключение вкладок: большой якорем внизу + указательный влево/вправо.
    @Published var tabSwitchEnabled: Bool { didSet { save(tabSwitchEnabled, "tabSwitchEnabled") } }
    @Published var tabSwipeDistance: Double { didSet { save(tabSwipeDistance, "tabSwipeDistance") } }
    /// Средний клик (открыть в фоне / закрыть вкладку): 3-пальцевый тап или клик.
    @Published var middleClickEnabled: Bool { didSet { save(middleClickEnabled, "middleClickEnabled") } }
    /// Режим тактильного отклика (кастомный Taptic Engine / системный / выкл) и сила (0 = тихий заводской, 1.0 = 100%).
    @Published var hapticStyle: HapticStyle { didSet { save(hapticStyle.rawValue, "hapticStyle") } }
    @Published var hapticIntensity: Double { didSet { save(hapticIntensity, "hapticIntensity") } }
    /// Минимальный прирост zTotal после щелчка (для режима Force Press).
    @Published var copyThreshold: Double { didSet { save(copyThreshold, "copyThreshold") } }
    @Published var pasteThreshold: Double { didSet { save(pasteThreshold, "pasteThreshold") } }
    /// Показывать иконку в строке меню macOS (по умолчанию включено).
    static let menuBarIconChangedNotification = Notification.Name("com.daniil.thumbbar.menuBarIconChanged")
    @Published var showMenuBarIcon: Bool {
        didSet {
            defaults.set(showMenuBarIcon, forKey: "showMenuBarIcon")
            NotificationCenter.default.post(name: Self.menuBarIconChangedNotification, object: nil)
        }
    }
    /// Подробная запись всех жестов и событий в ~/Library/Logs/ThumbBar/thumbbar.log (по умолчанию выключена).
    @Published var verboseLogging: Bool {
        didSet {
            defaults.set(verboseLogging, forKey: "verboseLogging")
            ThumbBarLog.shared.setVerbose(verboseLogging)
        }
    }
    /// Исключения по каждому типу жеста: GestureKind -> список приложений.
    @Published var exclusions: [GestureKind: [ExcludedApp]] { didSet { saveExclusions() } }

    var hasLaunchedBefore: Bool {
        defaults.bool(forKey: "hasLaunchedBefore")
    }

    func markLaunched() {
        defaults.set(true, forKey: "hasLaunchedBefore")
    }

    private init() {
        if let rawLang = defaults.string(forKey: "appLanguage"),
           let parsedLang = AppLanguage(rawValue: rawLang) {
            language = parsedLang
        } else {
            language = .system
        }

        if let rawUI = defaults.string(forKey: "interfaceMode"),
           let parsedUI = AppInterfaceMode(rawValue: rawUI) {
            interfaceMode = parsedUI
        } else {
            interfaceMode = .easy
        }
        windowSwitchEnabled = defaults.object(forKey: "windowSwitchEnabled") as? Bool ?? true
        zoneHeight = defaults.object(forKey: "thumbZoneHeight") as? Double ?? 0.08
        zoneWidth = defaults.object(forKey: "thumbZoneWidth") as? Double ?? 0.32
        triggerDistance = defaults.object(forKey: "triggerDistance") as? Double ?? 0.075
        scrubStep = defaults.object(forKey: "scrubStep") as? Double ?? 0.065
        commitDelay = defaults.object(forKey: "commitDelay") as? Double ?? 1.0
        invertDirection = defaults.object(forKey: "invertDirection") as? Bool ?? false

        if let rawSwipe = defaults.string(forKey: "windowSwipeMode"),
           let parsed = WindowSwipeMode(rawValue: rawSwipe) {
            windowSwipeMode = parsed
        } else {
            windowSwipeMode = .thumb
        }

        if let rawCP = defaults.string(forKey: "copyPasteMode"),
           let parsed = CopyPasteMode(rawValue: rawCP) {
            copyPasteMode = parsed
        } else {
            copyPasteMode = .thumbPinch
        }

        pinchDistance = defaults.object(forKey: "pinchDistance") as? Double ?? 0.065
        tabSwitchEnabled = defaults.object(forKey: "tabSwitchEnabled") as? Bool ?? true
        tabSwipeDistance = defaults.object(forKey: "tabSwipeDistance") as? Double ?? 0.065
        middleClickEnabled = defaults.object(forKey: "middleClickEnabled") as? Bool ?? true
        if let rawHaptic = defaults.string(forKey: "hapticStyle"),
           let parsedHaptic = HapticStyle(rawValue: rawHaptic) {
            hapticStyle = parsedHaptic
        } else {
            hapticStyle = .custom
        }
        hapticIntensity = defaults.object(forKey: "hapticIntensity") as? Double ?? 1.0
        copyThreshold = defaults.object(forKey: "copyThreshold") as? Double ?? 0.12
        pasteThreshold = defaults.object(forKey: "pasteThreshold") as? Double ?? 0.095
        showMenuBarIcon = defaults.object(forKey: "showMenuBarIcon") as? Bool ?? true
        verboseLogging = defaults.object(forKey: "verboseLogging") as? Bool ?? false
        exclusions = Self.loadExclusions(from: defaults)
        frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        L10n.setLanguage(language)
        ThumbBarLog.shared.setVerbose(verboseLogging)
        sync()
    }

    var gesture: GestureConfig { lock.withLock { $0 } }
    var isForceClickEnabled: Bool { lock.withLock { $0.copyPasteMode == .forcePress && $0.copyPasteAllowed } }
    var isThumbClickActive: Bool { lock.withLock { $0.copyPasteMode == .thumbClick && $0.copyPasteAllowed } }
    var isAnchorGestureActive: Bool {
        lock.withLock {
            ($0.copyPasteMode == .thumbPinch && $0.copyPasteAllowed) ||
            ($0.tabSwitchEnabled && $0.tabSwitchAllowed)
        }
    }
    var isMiddleClickActive: Bool { lock.withLock { $0.middleClickEnabled && $0.middleClickAllowed } }

    /// Упрощённый тумблер Copy/Paste для Easy Mode (сохраняет последний активный режим).
    var isCopyPasteEnabled: Bool {
        get { copyPasteMode != .off }
        set {
            if newValue {
                if let raw = defaults.string(forKey: "lastActiveCopyPasteMode"),
                   let parsed = CopyPasteMode(rawValue: raw), parsed != .off {
                    copyPasteMode = parsed
                } else {
                    copyPasteMode = .thumbPinch
                }
            } else {
                copyPasteMode = .off
            }
        }
    }

    /// Упрощённый выбор уровня тактильности для Easy Mode.
    var simpleHapticLevel: SimpleHapticLevel {
        get {
            if hapticStyle == .off { return .off }
            if hapticIntensity < 0.85 { return .soft }
            if hapticIntensity > 1.18 { return .crisp }
            return .normal
        }
        set {
            if newValue == .off {
                hapticStyle = .off
            } else {
                if hapticStyle == .off { hapticStyle = .custom }
                hapticIntensity = newValue.intensity
            }
        }
    }

    /// Все приложения, у которых есть хотя бы одно исключение (для простого списка в Easy Mode).
    var allExcludedApps: [(app: ExcludedApp, isPartial: Bool)] {
        var map: [String: (app: ExcludedApp, count: Int)] = [:]
        for kind in GestureKind.allCases {
            for app in exclusions[kind] ?? [] {
                if let existing = map[app.bundleID] {
                    map[app.bundleID] = (existing.app, existing.count + 1)
                } else {
                    map[app.bundleID] = (app, 1)
                }
            }
        }
        let total = GestureKind.allCases.count
        return map.values
            .sorted { $0.app.name.localizedCaseInsensitiveCompare($1.app.name) == .orderedAscending }
            .map { ($0.app, $0.count < total) }
    }

    func isAllExcluded(bundleID: String) -> Bool {
        GestureKind.allCases.allSatisfy { isExcluded($0, bundleID: bundleID) }
    }

    /// Сброс порогов, зон и режимов к эталонным значениям по умолчанию (список исключений и режим Easy/Pro не трогаем).
    func resetTuningToDefaults() {
        windowSwitchEnabled = true
        windowSwipeMode = .thumb
        copyPasteMode = .thumbPinch
        tabSwitchEnabled = true
        middleClickEnabled = true
        zoneHeight = 0.08
        zoneWidth = 0.32
        triggerDistance = 0.075
        scrubStep = 0.065
        commitDelay = 1.0
        invertDirection = false
        pinchDistance = 0.065
        tabSwipeDistance = 0.065
        hapticStyle = .custom
        hapticIntensity = 1.0
        copyThreshold = 0.12
        pasteThreshold = 0.095
    }

    /// Обновляется из AppDelegate при переключении активного приложения.
    func updateFrontmostApp(bundleID: String?) {
        let newID = bundleID ?? ""
        guard newID != frontmostBundleID else { return }
        frontmostBundleID = newID
        sync()
    }

    func isExcluded(_ kind: GestureKind, bundleID: String) -> Bool {
        exclusions[kind]?.contains(where: { $0.bundleID == bundleID }) ?? false
    }

    func excludedApps(for kind: GestureKind) -> [ExcludedApp] {
        exclusions[kind] ?? []
    }

    func addExclusion(_ app: ExcludedApp, for kind: GestureKind) {
        var list = exclusions[kind] ?? []
        guard !list.contains(where: { $0.bundleID == app.bundleID }) else { return }
        list.append(app)
        list.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        exclusions[kind] = list
    }

    func removeExclusion(bundleID: String, for kind: GestureKind) {
        var list = exclusions[kind] ?? []
        list.removeAll { $0.bundleID == bundleID }
        exclusions[kind] = list
    }

    func toggleExclusion(_ app: ExcludedApp, for kind: GestureKind) {
        if isExcluded(kind, bundleID: app.bundleID) {
            removeExclusion(bundleID: app.bundleID, for: kind)
        } else {
            addExclusion(app, for: kind)
        }
    }

    func excludeAll(for app: ExcludedApp) {
        for kind in GestureKind.allCases {
            addExclusion(app, for: kind)
        }
    }

    func includeAll(for bundleID: String) {
        for kind in GestureKind.allCases {
            removeExclusion(bundleID: bundleID, for: kind)
        }
    }

    private func save(_ value: Any, _ key: String) {
        defaults.set(value, forKey: key)
        sync()
    }

    private func saveExclusions() {
        var rawDict: [String: [ExcludedApp]] = [:]
        for (k, v) in exclusions { rawDict[k.rawValue] = v }
        if let data = try? JSONEncoder().encode(rawDict) {
            defaults.set(data, forKey: "exclusionsV1")
        }
        sync()
    }

    private static func loadExclusions(from defaults: UserDefaults) -> [GestureKind: [ExcludedApp]] {
        guard let data = defaults.data(forKey: "exclusionsV1"),
              let rawDict = try? JSONDecoder().decode([String: [ExcludedApp]].self, from: data)
        else { return [:] }
        var result: [GestureKind: [ExcludedApp]] = [:]
        for (k, v) in rawDict {
            if let kind = GestureKind(rawValue: k) {
                result[kind] = v
            }
        }
        return result
    }

    private func sync() {
        let front = frontmostBundleID
        var config = GestureConfig()
        config.zoneHeight = Float(zoneHeight)
        config.zoneWidth = Float(zoneWidth)
        config.triggerDistance = Float(triggerDistance)
        config.scrubStep = Float(scrubStep)
        config.windowSwitchEnabled = windowSwitchEnabled
        config.windowSwipeMode = windowSwipeMode
        config.copyPasteMode = copyPasteMode
        config.pinchDistance = Float(pinchDistance)
        config.tabSwitchEnabled = tabSwitchEnabled
        config.tabSwipeDistance = Float(tabSwipeDistance)
        config.middleClickEnabled = middleClickEnabled
        config.hapticStyle = hapticStyle
        config.hapticIntensity = Float(hapticIntensity)
        config.windowSwitchAllowed = front.isEmpty || !isExcluded(.windowSwitch, bundleID: front)
        config.copyPasteAllowed = front.isEmpty || !isExcluded(.copyPaste, bundleID: front)
        config.tabSwitchAllowed = front.isEmpty || !isExcluded(.tabSwitch, bundleID: front)
        config.middleClickAllowed = front.isEmpty || !isExcluded(.middleClick, bundleID: front)
        config.forceClickEnabled = (copyPasteMode == .forcePress) && config.copyPasteAllowed
        config.copyThreshold = Float(copyThreshold)
        config.pasteThreshold = Float(pasteThreshold)
        let snapshot = config
        lock.withLock { $0 = snapshot }
    }
}
