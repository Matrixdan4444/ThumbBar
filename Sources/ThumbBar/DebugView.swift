import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Высокочастотная модель: обновляется только когда в Pro-режиме открыт живой монитор трекпада
/// или настройка Force Press, не нагружая Easy Mode и остальные вкладки.
final class LiveTouchModel: ObservableObject {
    @Published var touches: [TouchPoint] = []
    @Published var phase = "idle"
    @Published var cursorMode = "off"
    @Published var peakZ2: Float = 0
    @Published var peakZ3: Float = 0

    func resetPeaks() {
        peakZ2 = 0
        peakZ3 = 0
    }
}

/// Низкочастотная модель: меняется только при действиях, смене окон или открытии настроек.
final class DebugModel: ObservableObject {
    @Published var lastSwipe = "—"
    @Published var lastForceClick = "—"
    @Published var axTrusted = false
    @Published var eventTapRunning = false
    @Published var deviceCount: Int32 = 0
    @Published var hasActuator = false
    @Published var launchAtLogin = false
    @Published var launchAtLoginNeedsApproval = false
    @Published var launchAtLoginError: String?
    @Published var showWelcomeBanner = false
    @Published var stack: [String] = []
    @Published var runningApps: [ExcludedApp] = []

    func refreshLaunchAtLogin() {
        launchAtLogin = LaunchAtLogin.isEnabled
        launchAtLoginNeedsApproval = LaunchAtLogin.requiresApproval
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = LaunchAtLogin.setEnabled(enabled)
        refreshLaunchAtLogin()
    }

    func resetLastAction() {
        lastForceClick = "—"
    }

    func refreshRunningApps() {
        let ownID = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        runningApps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> ExcludedApp? in
                guard let id = app.bundleIdentifier, id != ownID, seen.insert(id).inserted else { return nil }
                return ExcludedApp(bundleID: id, name: app.localizedName ?? id)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

private enum ProTab: String, CaseIterable {
    case gestures
    case trackpad
    case haptics
    case diagnostics

    var title: String {
        switch self {
        case .gestures: return L10n.t("Жесты", "Gestures")
        case .trackpad: return L10n.t("Трекпад", "Trackpad")
        case .haptics: return "Taptic"
        case .diagnostics: return L10n.t("Отладка", "Debug")
        }
    }
}

private enum AppIconCache {
    private static var cache: [String: NSImage] = [:]

    static func icon(for bundleID: String) -> NSImage? {
        if let cached = cache[bundleID] { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let img = NSWorkspace.shared.icon(forFile: url.path)
        cache[bundleID] = img
        return img
    }
}

// MARK: - Нативные строительные блоки

private struct SettingsCard<Content: View>: View {
    let title: String?
    @ViewBuilder let content: () -> Content

    init(_ title: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
            }
            VStack(alignment: .leading, spacing: 11) {
                content()
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.75)
            )
        }
    }
}

private struct StatusPill: View {
    let label: String
    let value: String
    let ok: Bool?

    var body: some View {
        HStack(spacing: 5) {
            if let ok {
                Circle()
                    .fill(ok ? Color(nsColor: .systemGreen) : Color(nsColor: .systemRed))
                    .frame(width: 6, height: 6)
            }
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.05), in: Capsule())
    }
}

private struct EasyGestureRow: View {
    let symbol: String
    let title: String
    let description: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(isOn ? 0.08 : 0.04))
                    .frame(width: 34, height: 34)
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(isOn ? .primary : .tertiary)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(isOn ? .primary : .secondary)
                Text(description)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
        }
    }
}

// MARK: - Изолированный живой монитор трекпада (Canvas)

private struct LiveTrackpadSection: View {
    @ObservedObject var live: LiveTouchModel
    let config: GestureConfig
    let lastSwipe: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Canvas { ctx, size in
                let w = size.width
                let h = size.height

                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.primary.opacity(0.06)))

                let barH = h * CGFloat(config.zoneHeight)

                let anchorX = w * CGFloat(config.anchorMinX)
                let anchorW = w * CGFloat(config.anchorMaxX - config.anchorMinX)
                let anchorRect = CGRect(x: anchorX, y: h - barH, width: anchorW, height: barH)
                ctx.fill(Path(roundedRect: anchorRect, cornerRadius: 5), with: .color(.primary.opacity(0.06)))

                let barW = w * CGFloat(config.zoneWidth)
                let barX = (w - barW) / 2
                let barRect = CGRect(x: barX, y: h - barH, width: barW, height: barH)
                ctx.fill(Path(roundedRect: barRect, cornerRadius: 5), with: .color(.orange.opacity(0.24)))

                for t in live.touches {
                    let active = t.stage == 3 || t.stage == 4
                    let palm = config.isPalm(t)
                    let inBottom = config.isInThumbZone(t)
                    let inAnchor = config.isInThumbAnchorZone(t)
                    let color: Color = !active ? Color.gray.opacity(0.35)
                        : (palm ? Color.red.opacity(0.45) : (inBottom ? .orange : (inAnchor ? Color.orange.opacity(0.6) : .primary.opacity(0.85))))
                    let r: CGFloat = palm ? 17 : 12
                    let cx = CGFloat(t.x) * w
                    let cy = (1 - CGFloat(t.y)) * h
                    let dot = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
                    ctx.fill(Path(ellipseIn: dot), with: .color(color))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
            )
            .aspectRatio(1 / 0.62, contentMode: .fit)

            HStack(spacing: 8) {
                StatusPill(label: L10n.t("Фаза", "Phase"), value: live.phase, ok: nil)
                StatusPill(label: L10n.t("Курсор", "Cursor"), value: live.cursorMode, ok: nil)
                StatusPill(label: L10n.t("Жест", "Gesture"), value: lastSwipe, ok: nil)
            }
        }
    }
}

private struct ForcePressPeaksRow: View {
    @ObservedObject var live: LiveTouchModel
    let onReset: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            StatusPill(label: L10n.t("Пик 2п", "Peak 2F"), value: String(format: "%.2f", live.peakZ2), ok: nil)
            StatusPill(label: L10n.t("Пик 3п", "Peak 3F"), value: String(format: "%.2f", live.peakZ3), ok: nil)
            Spacer()
            Button(L10n.t("Сброс", "Reset"), action: onReset)
                .controlSize(.small)
        }
    }
}

// MARK: - Главное окно настроек (Easy Mode + Pro Mode)

struct DebugView: View {
    @ObservedObject var model: DebugModel
    let live: LiveTouchModel
    let onLiveMonitorChanged: (Bool) -> Void
    let onOpenAccessibility: () -> Void
    let onResetAccessibility: () -> Void
    @ObservedObject var settings = Settings.shared

    @State private var proTab: ProTab = .gestures
    @State private var selectedExclusionKind: GestureKind = .copyPaste

    private var needsLiveTouchFeed: Bool {
        guard settings.interfaceMode == .pro else { return false }
        return proTab == .trackpad || (proTab == .gestures && settings.copyPasteMode == .forcePress)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            Divider().opacity(0.5)

            if !model.axTrusted {
                accessibilityBanner
                    .padding(.horizontal, 18)
                    .padding(.top, 14)
            } else if model.showWelcomeBanner {
                welcomeBanner
                    .padding(.horizontal, 18)
                    .padding(.top, 14)
            }

            if settings.interfaceMode == .pro {
                Picker("", selection: $proTab) {
                    ForEach(ProTab.allCases, id: \.self) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 4)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if settings.interfaceMode == .easy {
                        easyContent
                    } else {
                        proContent
                    }
                }
                .padding(18)
            }
        }
        .id(settings.language)
        .frame(minWidth: 460, idealWidth: 530, minHeight: 420, idealHeight: 620)
        .onAppear { onLiveMonitorChanged(needsLiveTouchFeed) }
        .onChange(of: settings.interfaceMode) { _, _ in onLiveMonitorChanged(needsLiveTouchFeed) }
        .onChange(of: proTab) { _, _ in onLiveMonitorChanged(needsLiveTouchFeed) }
        .onChange(of: settings.copyPasteMode) { _, _ in onLiveMonitorChanged(needsLiveTouchFeed) }
    }

    // MARK: - Шапка окна

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 1) {
                Text("ThumbBar")
                    .font(.system(size: 14, weight: .semibold))
                HStack(spacing: 5) {
                    let ready = model.axTrusted && model.eventTapRunning && model.deviceCount > 0
                    Circle()
                        .fill(ready ? Color(nsColor: .systemGreen) : Color(nsColor: .systemOrange))
                        .frame(width: 6, height: 6)
                    Text(ready
                        ? L10n.t("Активен", "Active")
                        : (!model.axTrusted
                            ? L10n.t("Нужен доступ", "Permission needed")
                            : L10n.t("Ожидание трекпада", "Waiting for trackpad")))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Picker("", selection: $settings.interfaceMode) {
                ForEach(AppInterfaceMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 150)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var accessibilityBanner: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 16))
                .foregroundStyle(Color(nsColor: .systemOrange))
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("Нужен доступ в «Универсальном доступе»", "Accessibility permission needed"))
                    .font(.system(size: 13, weight: .semibold))
                Text(L10n.t(
                    "Он нужен, чтобы ThumbBar мог переключать окна, вкладки и копировать текст. После включения всё заработает само.",
                    "ThumbBar needs Accessibility access to switch windows, tabs, and copy or paste. Everything starts working automatically once enabled."
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(L10n.t(
                    "Обновили ThumbBar, а тумблер уже включён? Нажмите «Сбросить запись» — macOS обновит разрешение для новой версии.",
                    "Updated ThumbBar and the toggle is already on? Click “Reset Entry” so macOS refreshes permission for the new build."
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button(L10n.t("Открыть настройки", "Open Settings"), action: onOpenAccessibility)
                    Button(L10n.t("Сбросить запись", "Reset Entry"), action: onResetAccessibility)
                }
                .controlSize(.small)
                .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color(nsColor: .systemOrange).opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color(nsColor: .systemOrange).opacity(0.30), lineWidth: 0.75)
        )
    }

    private var welcomeBanner: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "sparkles")
                .font(.system(size: 16))
                .foregroundStyle(Color(nsColor: .controlAccentColor))
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.t("Добро пожаловать в ThumbBar", "Welcome to ThumbBar"))
                    .font(.system(size: 13, weight: .semibold))
                Text(L10n.t(
                    "Все жесты уже готовы к работе. Если закрыть это окно, ThumbBar останется в строке меню наверху экрана.",
                    "All gestures are ready to use. When you close this window, ThumbBar stays in the menu bar at the top of your screen."
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button {
                model.showWelcomeBanner = false
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
        .padding(12)
        .background(Color(nsColor: .controlAccentColor).opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color(nsColor: .controlAccentColor).opacity(0.24), lineWidth: 0.75)
        )
    }

    // MARK: - Easy Mode («Простой»)

    @ViewBuilder
    private var easyContent: some View {
        SettingsCard(L10n.t("Жесты трекпада", "Trackpad Gestures")) {
            EasyGestureRow(
                symbol: "rectangle.stack",
                title: L10n.t("Переключение окон", "Window Switching"),
                description: L10n.t(
                    "Большой палец у нижнего края: короткий свайп — прошлое окно, ведите дальше — выбор из ленты.",
                    "Thumb along the bottom edge: quick flick for the previous window, hold and slide to pick from the strip."
                ),
                isOn: $settings.windowSwitchEnabled
            )

            if settings.windowSwitchEnabled {
                HStack {
                    Spacer().frame(width: 46)
                    Toggle(L10n.t("Обратное направление (влево — назад)", "Reverse direction (left goes back)"), isOn: $settings.invertDirection)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }

            Divider().opacity(0.35)

            EasyGestureRow(
                symbol: "doc.on.doc",
                title: L10n.t("Копировать и вставить", "Copy & Paste"),
                description: L10n.t(
                    "Большой палец у нижнего края: указательный к нему — Скопировать, вверх — Вставить, 2 пальца вверх — Вставить с новой строки.",
                    "Thumb at the bottom edge: curl index in to Copy, extend up to Paste, or extend 2 fingers up to Paste on a new line."
                ),
                isOn: Binding(
                    get: { settings.isCopyPasteEnabled },
                    set: { settings.isCopyPasteEnabled = $0 }
                )
            )

            Divider().opacity(0.35)

            EasyGestureRow(
                symbol: "arrow.left.arrow.right",
                title: L10n.t("Переключение вкладок", "Tab Switching"),
                description: L10n.t(
                    "Удерживая большой палец у нижнего края, смахните указательным влево или вправо (Chrome, Safari, Finder, VS Code).",
                    "Hold your thumb at the bottom edge and swipe left or right with your index finger (Chrome, Safari, Finder, VS Code)."
                ),
                isOn: $settings.tabSwitchEnabled
            )

            Divider().opacity(0.35)

            EasyGestureRow(
                symbol: "cursorarrow.click.2",
                title: L10n.t("Средний клик", "Middle Click"),
                description: L10n.t(
                    "Касание или нажатие тремя пальцами — открыть ссылку в новой вкладке или закрыть вкладку.",
                    "Tap or click with three fingers to open links in a new tab or close tabs."
                ),
                isOn: $settings.middleClickEnabled
            )
        }

        SettingsCard(L10n.t("Отклик трекпада", "Trackpad Feedback")) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("Тактильный отклик", "Haptic Feedback"))
                        .font(.system(size: 13, weight: .medium))
                    Text(L10n.t("Виброотдача трекпада при срабатывании жестов.", "Subtle trackpad vibration when a gesture triggers."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Picker("", selection: Binding(
                    get: { settings.simpleHapticLevel },
                    set: { newLevel in
                        settings.simpleHapticLevel = newLevel
                        if newLevel != .off {
                            previewHaptic(.windowCommit)
                        }
                    }
                )) {
                    ForEach(SimpleHapticLevel.allCases, id: \.self) { level in
                        Text(level.title).tag(level)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 230)
            }
        }

        SettingsCard(L10n.t("Не мешать в приложениях", "Ignore in Apps")) {
            let entries = settings.allExcludedApps
            HStack {
                Text(L10n.t(
                    "Жесты ThumbBar не будут срабатывать в выбранных приложениях.",
                    "ThumbBar gestures will pause automatically in selected apps."
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                addExclusionMenu(forAllGestures: true)
            }

            if !entries.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(entries, id: \.app.id) { entry in
                        HStack(spacing: 8) {
                            if let icon = AppIconCache.icon(for: entry.app.bundleID) {
                                Image(nsImage: icon)
                                    .resizable()
                                    .frame(width: 20, height: 20)
                            }
                            Text(entry.app.name)
                                .font(.system(size: 13))
                            if entry.isPartial {
                                Text(L10n.t("не все жесты", "partial"))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.primary.opacity(0.06), in: Capsule())
                            }
                            Spacer()
                            Button {
                                settings.includeAll(for: entry.app.bundleID)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.top, 2)
            }
        }

        SettingsCard(L10n.t("Общие", "General")) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("Запускать при входе в систему", "Launch at Login"))
                        .font(.system(size: 13, weight: .medium))
                    Text(L10n.t("ThumbBar будет автоматически запускаться после включения Mac.", "Automatically start ThumbBar when you sign in to your Mac."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { model.setLaunchAtLogin($0) }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
            }

            if model.launchAtLoginNeedsApproval {
                HStack(spacing: 8) {
                    Text(L10n.t("Подтвердите ThumbBar в «Объектах входа» в Системных настройках.", "Approve ThumbBar under Login Items in System Settings."))
                        .font(.caption)
                        .foregroundStyle(Color(nsColor: .systemOrange))
                    Spacer()
                    Button(L10n.t("Открыть…", "Open…")) {
                        LaunchAtLogin.openLoginItemsSettings()
                    }
                    .controlSize(.small)
                }
            } else if let err = model.launchAtLoginError {
                Text(L10n.launchAtLoginError(err))
                    .font(.caption)
                    .foregroundStyle(Color(nsColor: .systemRed))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider().opacity(0.35)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("Показывать иконку в строке меню", "Show menu bar icon"))
                        .font(.system(size: 13, weight: .medium))
                    Text(L10n.t(
                        "Если скрыть, настройки всегда можно открыть повторным запуском ThumbBar из Spotlight или «Программ».",
                        "If hidden, reopen Settings anytime by launching ThumbBar from Spotlight or Applications."
                    ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: $settings.showMenuBarIcon)
                    .toggleStyle(.switch)
                    .labelsHidden()
            }

            Divider().opacity(0.35)

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("Язык", "Language"))
                        .font(.system(size: 13, weight: .medium))
                    Text(L10n.t("Язык интерфейса и всплывающих подсказок.", "Interface and HUD language."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Picker("", selection: $settings.language) {
                    ForEach(AppLanguage.allCases, id: \.self) { lang in
                        Text(lang.title).tag(lang)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 230)
            }
        }

        HStack {
            Text(L10n.t("Нужна тонкая настройка жестов, отклика и отладка?", "Need fine-grained gesture tuning, haptics, or diagnostics?"))
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button(L10n.t("Режим Pro →", "Pro Mode →")) {
                settings.interfaceMode = .pro
            }
            .buttonStyle(.link)
            .font(.caption)
        }
        .padding(.horizontal, 4)
    }

    // MARK: - Pro Mode (4 вкладки)

    @ViewBuilder
    private var proContent: some View {
        switch proTab {
        case .gestures:
            proGesturesTab
        case .trackpad:
            proTrackpadTab
        case .haptics:
            proHapticsTab
        case .diagnostics:
            proDiagnosticsTab
        }
    }

    @ViewBuilder
    private var proGesturesTab: some View {
        SettingsCard(L10n.t("Переключение окон", "Window Switching")) {
            Toggle(L10n.t("Включить переключение окон", "Enable window switching"), isOn: $settings.windowSwitchEnabled)
                .font(.system(size: 13, weight: .medium))

            if settings.windowSwitchEnabled {
                HStack {
                    Text(L10n.t("Способ", "Mode")).font(.system(size: 13)).frame(width: 100, alignment: .leading)
                    Picker("", selection: $settings.windowSwipeMode) {
                        ForEach(WindowSwipeMode.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                slider(L10n.t("Дистанция свайпа", "Swipe distance"), value: $settings.triggerDistance, range: 0.03...0.25, format: "%.0f%%", scale: 100)
                if settings.windowSwipeMode == .thumb {
                    slider(L10n.t("Шаг ленты", "Scrub step"), value: $settings.scrubStep, range: 0.03...0.11, format: "%.1f%%", scale: 100)
                }
                slider(L10n.t("Задержка фиксации", "Commit delay"), value: $settings.commitDelay, range: 0.3...2.5, format: L10n.t("%.1f с", "%.1f s"), scale: 1)
                Toggle(L10n.t("Обратное направление (влево — назад)", "Reverse direction (left goes back)"), isOn: $settings.invertDirection)
                    .font(.system(size: 13))
            }
        }

        SettingsCard(L10n.t("Копирование и вставка", "Copy & Paste")) {
            HStack {
                Text(L10n.t("Способ", "Mode")).font(.system(size: 13)).frame(width: 100, alignment: .leading)
                Picker("", selection: $settings.copyPasteMode) {
                    ForEach(CopyPasteMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            if settings.copyPasteMode == .thumbClick {
                Text(L10n.t(
                    "Удерживая большой палец у нижнего края, нажмите трекпад: 1 палец сверху — копировать, 2 — вставить.",
                    "Hold your thumb at the bottom edge and click: 1 finger above to Copy, 2 fingers to Paste."
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if settings.copyPasteMode == .thumbPinch {
                Text(L10n.t(
                    "Большой палец у нижнего края: указательный к нему — копировать, вверх — вставить, два пальца вверх — вставить с новой строки (⇧↩ + ⌘V).",
                    "Thumb at the bottom edge: curl index in to Copy, extend up to Paste, or extend 2 fingers up to Paste on a new line (⇧↩ + ⌘V)."
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                slider(L10n.t("Дистанция сведения", "Pinch distance"), value: $settings.pinchDistance, range: 0.03...0.15, format: "%.0f%%", scale: 100)
            } else if settings.copyPasteMode == .forcePress {
                ForcePressPeaksRow(live: live) {
                    live.resetPeaks()
                    model.resetLastAction()
                }
                slider(L10n.t("Усилие · 2 пальца", "Force · 2 fingers"), value: $settings.copyThreshold, range: 0.02...0.40, format: "%.3f", scale: 1)
                slider(L10n.t("Усилие · 3 пальца", "Force · 3 fingers"), value: $settings.pasteThreshold, range: 0.02...0.40, format: "%.3f", scale: 1)
            }
        }

        SettingsCard(L10n.t("Вкладки и средний клик", "Tabs & Middle Click")) {
            Toggle(L10n.t("Вкладки — большой у края и свайп указательным", "Tabs — thumb anchor + index swipe"), isOn: $settings.tabSwitchEnabled)
                .font(.system(size: 13))
            if settings.tabSwitchEnabled {
                slider(L10n.t("Дистанция свайпа", "Swipe distance"), value: $settings.tabSwipeDistance, range: 0.03...0.15, format: "%.0f%%", scale: 100)
            }

            Divider().opacity(0.35)

            Toggle(L10n.t("Средний клик — касание или нажатие тремя пальцами", "Middle click — three-finger tap or click"), isOn: $settings.middleClickEnabled)
                .font(.system(size: 13))
        }

        SettingsCard(L10n.t("Исключения по жестам", "Per-Gesture Exclusions")) {
            proExclusionsSection
        }
    }

    @ViewBuilder
    private var proTrackpadTab: some View {
        SettingsCard(L10n.t("Монитор касаний и зона трекпада", "Live Touch Monitor & Zone")) {
            LiveTrackpadSection(live: live, config: settings.gesture, lastSwipe: model.lastSwipe)

            Text(L10n.t(
                "Оранжевая полоса — зона переключения окон (по вырезу крышки); широкая полоса — опора для копирования и вкладок; красные точки — отсечённая ладонь.",
                "Orange bar — window switcher zone (aligned with the lid notch); wider strip — anchor zone for Copy/Paste and Tabs; red dots — rejected palm."
            ))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            slider(L10n.t("Высота зоны", "Zone height"), value: $settings.zoneHeight, range: 0.04...0.25, format: "%.0f%%", scale: 100)
            slider(L10n.t("Ширина зоны", "Zone width"), value: $settings.zoneWidth, range: 0.20...1.00, format: "%.0f%%", scale: 100)

            Divider().opacity(0.35)

            HStack {
                Text(L10n.t(
                    "Вернуть настройки жестов, зоны трекпада и отклика к значениям по умолчанию.",
                    "Restore gesture thresholds, trackpad zone, and haptic settings to defaults."
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L10n.t("Сбросить по умолчанию", "Reset to Defaults")) {
                    settings.resetTuningToDefaults()
                }
                .controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private var proHapticsTab: some View {
        SettingsCard("Taptic Engine") {
            HStack {
                Text(L10n.t("Режим", "Mode"))
                    .font(.system(size: 13))
                    .frame(width: 100, alignment: .leading)
                Picker("", selection: $settings.hapticStyle) {
                    ForEach(HapticStyle.allCases, id: \.self) { style in
                        Text(style.title).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            if settings.hapticStyle == .custom {
                slider(L10n.t("Сила отклика", "Strength"), value: $settings.hapticIntensity, range: 0.0...1.8, format: "%.0f%%", scale: 100)
                Text(L10n.t(
                    "0% — самый тихий отклик; 100% — сбалансированная сила (чуть отчётливее системного клика).",
                    "0% — quietest pulse; 100% — balanced default (slightly crisper than a system click)."
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if settings.hapticStyle != .off {
                Divider().opacity(0.35)
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.t(
                        "Проверка отклика (после нажатия оставьте палец на трекпаде):",
                        "Test haptics (keep your finger resting on the trackpad after clicking):"
                    ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        ForEach([HapticCue.scrubStep, .windowCommit, .scrubCancel, .edge], id: \.self) { cue in
                            Button(cue.title) { previewHaptic(cue) }
                        }
                    }
                    HStack(spacing: 6) {
                        ForEach([HapticCue.copy, .paste, .tab, .middleClick], id: \.self) { cue in
                            Button(cue.title) { previewHaptic(cue) }
                        }
                    }
                }
                .controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private var proDiagnosticsTab: some View {
        SettingsCard(L10n.t("Состояние", "Status")) {
            HStack(spacing: 8) {
                StatusPill(label: "AX", value: model.axTrusted ? L10n.t("да", "yes") : L10n.t("нет", "no"), ok: model.axTrusted)
                StatusPill(label: "Tap", value: model.eventTapRunning ? L10n.t("да", "yes") : L10n.t("нет", "no"), ok: model.eventTapRunning)
                StatusPill(label: "MT", value: "\(model.deviceCount)", ok: model.deviceCount > 0)
                StatusPill(label: "Taptic", value: model.hasActuator ? "MT" : "sys", ok: model.hasActuator)
            }
            HStack(spacing: 8) {
                StatusPill(label: L10n.t("Последнее действие", "Last action"), value: model.lastForceClick, ok: nil)
                StatusPill(label: L10n.t("Окна", "Windows"), value: model.lastSwipe, ok: nil)
            }
        }

        SettingsCard(L10n.t("Журнал событий", "Event Log")) {
            Toggle(L10n.t("Подробный журнал жестов", "Verbose gesture logging"), isOn: $settings.verboseLogging)
                .font(.system(size: 13, weight: .medium))

            Text(L10n.verboseLogHint(ThumbBarLog.shared.displayPath))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider().opacity(0.35)

            HStack(spacing: 6) {
                Text(L10n.t("Метка:", "Marker:")).foregroundStyle(.secondary).font(.caption)
                Button(L10n.t("Окна", "Windows")) { ThumbBarLog.shared.mark("thumb swipe") }
                Button(L10n.t("Вкладки", "Tabs")) { ThumbBarLog.shared.mark("tabs") }
                Button(L10n.t("Сведение", "Pinch")) { ThumbBarLog.shared.mark("thumb pinch") }
                Button(L10n.t("Средний", "Middle")) { ThumbBarLog.shared.mark("middle click") }
                Spacer()
            }
            .controlSize(.small)

            HStack(spacing: 8) {
                Button(L10n.t("Показать в Finder", "Show in Finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([ThumbBarLog.shared.fileURL])
                }
                Button(L10n.t("Очистить", "Clear")) {
                    ThumbBarLog.shared.clear()
                }
                Spacer()
            }
            .controlSize(.small)
        }

        SettingsCard(L10n.t("История окон", "Window History")) {
            if model.stack.isEmpty {
                Text(L10n.t("Список пока пуст — переключитесь между парой окон.", "History is empty — switch between a couple of windows."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(model.stack.prefix(8).enumerated()), id: \.offset) { i, title in
                        Text("\(i + 1). \(title)")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(i == 0 ? .primary : .secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    // MARK: - Исключения (Pro)

    private var proExclusionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("", selection: $selectedExclusionKind) {
                    ForEach(GestureKind.allCases, id: \.self) { kind in
                        let count = settings.excludedApps(for: kind).count
                        Text(count > 0 ? "\(kind.title) (\(count))" : kind.title).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                addExclusionMenu(forAllGestures: false)
            }

            let apps = settings.excludedApps(for: selectedExclusionKind)
            if apps.isEmpty {
                Text(L10n.noExclusions(for: selectedExclusionKind.title))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(apps) { app in
                        HStack(spacing: 8) {
                            if let icon = AppIconCache.icon(for: app.bundleID) {
                                Image(nsImage: icon)
                                    .resizable()
                                    .frame(width: 18, height: 18)
                            }
                            Text(app.name)
                                .font(.system(size: 13))
                            Text(app.bundleID)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer()
                            Button {
                                settings.removeExclusion(bundleID: app.bundleID, for: selectedExclusionKind)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func addExclusionMenu(forAllGestures: Bool) -> some View {
        Menu(forAllGestures ? L10n.t("+ Добавить…", "+ Add…") : "+") {
            if !model.runningApps.isEmpty {
                Section(L10n.t("Запущенные приложения", "Running Apps")) {
                    ForEach(model.runningApps) { app in
                        Button(app.name) {
                            if forAllGestures {
                                settings.excludeAll(for: app)
                            } else {
                                settings.addExclusion(app, for: selectedExclusionKind)
                            }
                        }
                        .disabled(forAllGestures
                            ? settings.isAllExcluded(bundleID: app.bundleID)
                            : settings.isExcluded(selectedExclusionKind, bundleID: app.bundleID))
                    }
                }
            }
            Divider()
            Button(L10n.t("Выбрать приложение…", "Choose App…")) {
                pickApplicationBundle(forAllGestures: forAllGestures)
            }
        }
        .fixedSize()
        .controlSize(.small)
    }

    private func pickApplicationBundle(forAllGestures: Bool) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { continue }
            let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? url.deletingPathExtension().lastPathComponent
            let excluded = ExcludedApp(bundleID: id, name: name)
            if forAllGestures {
                settings.excludeAll(for: excluded)
            } else {
                settings.addExclusion(excluded, for: selectedExclusionKind)
            }
        }
    }

    // MARK: - Helpers

    private func previewHaptic(_ cue: HapticCue) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
            Haptics.play(cue)
        }
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                        format: String, scale: Double) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 13))
                .frame(width: 145, alignment: .leading)
            Slider(value: value, in: range)
            Text(String(format: format, value.wrappedValue * scale))
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .trailing)
        }
    }
}
