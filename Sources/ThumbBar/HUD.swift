import AppKit
import QuartzCore
import SwiftUI

struct HUDWindowItem: Identifiable {
    let id: CGWindowID
    let icon: NSImage?
    let appName: String
    let title: String
}

enum HUDActionStyle: Equatable {
    case copy
    case paste
    case pasteNewLine
    case tabNext
    case tabPrev
    case info(String)

    var title: String {
        switch self {
        case .copy: return L10n.t("Скопировано", "Copied")
        case .paste: return L10n.t("Вставлено", "Pasted")
        case .pasteNewLine: return L10n.t("Вставлено ↵", "Pasted ↵")
        case .tabNext, .tabPrev: return L10n.t("Вкладка", "Tab")
        case .info(let text): return text
        }
    }

    var symbol: String {
        switch self {
        case .copy: return "doc.on.doc"
        case .paste, .pasteNewLine: return "clipboard"
        case .tabNext: return "arrow.right"
        case .tabPrev: return "arrow.left"
        case .info: return "info"
        }
    }

    var symbolTrailing: Bool {
        self == .tabNext
    }
}

final class HUDModel: ObservableObject {
    @Published var items: [HUDWindowItem] = []
    @Published var selectedIndex = 0
    @Published var originIndex = 0
    @Published var reversed = false
    @Published var isScrubbing = false
    @Published var action: HUDActionStyle?
    @Published var maxVisible = 8
}

/// Чистая математика адаптивной геометрии HUD (легко проверяется тестами на 13", 16", с Dock и без Dock).
enum HUDLayout {
    static let tileWidth: CGFloat = 68
    static let tileSpacing: CGFloat = 6
    static let padX: CGFloat = 40
    static let padY: CGFloat = 34

    /// Сколько плиток скраббера безопасно поместится на данном экране (от 3 до 8).
    static func maxVisibleTiles(forVisibleWidth visibleWidth: CGFloat) -> Int {
        let budget = max(280, visibleWidth * 0.78)
        let raw = Int((budget - 68) / (tileWidth + tileSpacing))
        return max(3, min(8, raw))
    }

    /// Гарантированная минимальная ширина пилюли, чтобы текст гарантированно не обрезался на macOS 14–27.
    static func guaranteedPillSize(for title: String, maxWidth: CGFloat) -> CGSize {
        let font = NSFont.systemFont(ofSize: 13.5, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .kern: -0.15,
        ]
        let textW = ceil((title as NSString).size(withAttributes: attrs).width)
        // glyph (26) + spacing (10) + horizontal padding (9 + 16 = 25) + safety buffer (10)
        let width = min(maxWidth, max(96, textW + 71))
        return CGSize(width: width, height: 42)
    }

    /// Гарантированный минимальный размер скраббера для заданного числа видимых плиток.
    static func guaranteedScrubberSize(visibleCount: Int, hasOverflow: Bool, maxWidth: CGFloat) -> CGSize {
        let count = max(1, visibleCount)
        let stripW = CGFloat(count) * tileWidth + CGFloat(max(0, count - 1)) * tileSpacing
        let chevronsW: CGFloat = hasOverflow ? 32 : 0
        let width = min(maxWidth, max(256, stripW + chevronsW + 36))
        return CGSize(width: width, height: 118)
    }

    /// Фрейм `NSPanel` (с учётом невидимого буфера `padX`/`padY`), чтобы само стекло всегда лежало
    /// на стабильном низком расстоянии: 14 pt над Dock (если Dock снизу) или 24 pt от нижней кромки экрана.
    static func panelFrame(contentSize: CGSize, screenFrame: NSRect, visibleFrame: NSRect) -> NSRect {
        let panelW = ceil(contentSize.width + padX * 2)
        let panelH = ceil(contentSize.height + padY * 2)

        let hasBottomDock = visibleFrame.minY > screenFrame.minY + 4
        let bottomGap: CGFloat = hasBottomDock ? 14 : 24
        let glassBottomY = visibleFrame.minY + bottomGap
        let panelY = round(glassBottomY - padY)

        let minPanelX = visibleFrame.minX + 12 - padX
        let maxPanelX = visibleFrame.maxX - 12 - contentSize.width - padX
        let centeredX = visibleFrame.midX - panelW / 2
        let clampedX = minPanelX <= maxPanelX ? min(max(centeredX, minPanelX), maxPanelX) : centeredX

        return NSRect(x: round(clampedX), y: panelY, width: panelW, height: panelH)
    }
}

// MARK: - Монохромная хрустальная линза выделения (без синей заливки)

private struct SelectionLensView: View {
    @Environment(\.colorScheme) private var scheme
    let isCancel: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)

        if isCancel {
            // При наведении на исходное окно (отмена) — спокойный нейтральный контур без акцента.
            shape
                .fill(Color.primary.opacity(scheme == .dark ? 0.06 : 0.04))
                .overlay(
                    shape.strokeBorder(Color.primary.opacity(scheme == .dark ? 0.16 : 0.12), lineWidth: 0.75)
                )
        } else if scheme == .dark {
            // Тёмная тема: чистое светлое матово-хрустальное возвышение со specular-гранью сверху.
            shape
                .fill(Color.white.opacity(0.14))
                .overlay(
                    shape.fill(
                        LinearGradient(
                            colors: [.white.opacity(0.12), .clear],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                )
                .overlay(
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.36), .white.opacity(0.08)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
                )
        } else {
            // Светлая тема: жемчужно-белая призма с мягкой тенью и бликом по верхней кромке.
            shape
                .fill(Color.white.opacity(0.66))
                .overlay(
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.95), .black.opacity(0.08)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
                )
                .shadow(color: .black.opacity(0.08), radius: 6, x: 0, y: 2)
        }
    }
}

// MARK: - Внутренний SwiftUI-контент (живёт внутри нативного NSGlassEffectView)

struct HUDContentView: View {
    @ObservedObject var model: HUDModel
    @Environment(\.colorScheme) private var scheme
    @Namespace private var selectionNS

    private let tileWidth: CGFloat = HUDLayout.tileWidth
    private let tileSpacing: CGFloat = HUDLayout.tileSpacing

    var body: some View {
        Group {
            if !model.items.isEmpty {
                scrubberStrip
            } else if let action = model.action {
                actionPill(action)
            } else {
                Color.clear.frame(width: 1, height: 1)
            }
        }
        .fixedSize()
    }

    // MARK: - Минималистичная стеклянная пилюля (Copy / Paste / Вкладки / сообщения)

    private func actionPill(_ action: HUDActionStyle) -> some View {
        HStack(spacing: 10) {
            if !action.symbolTrailing {
                actionGlyph(action)
            }

            Text(action.title)
                .font(.system(size: 13.5, weight: .medium))
                .tracking(-0.15)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            if action.symbolTrailing {
                actionGlyph(action)
            }
        }
        .padding(.leading, action.symbolTrailing ? 16 : 9)
        .padding(.trailing, action.symbolTrailing ? 9 : 16)
        .padding(.vertical, 8)
        .fixedSize()
    }

    private func actionGlyph(_ action: HUDActionStyle) -> some View {
        ZStack {
            Circle()
                .fill(Color.primary.opacity(scheme == .dark ? 0.11 : 0.07))
                .frame(width: 26, height: 26)
            Image(systemName: action.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary.opacity(0.90))
        }
    }

    // MARK: - Воздушная стеклянная лента окон (скраббер)

    private var scrubberStrip: some View {
        let range = visibleRange()
        let orderedIndices = model.reversed ? Array(range.reversed()) : Array(range)
        let hasMoreLeft = model.reversed ? (range.upperBound < model.items.count) : (range.lowerBound > 0)
        let hasMoreRight = model.reversed ? (range.lowerBound > 0) : (range.upperBound < model.items.count)
        let stripWidth = CGFloat(orderedIndices.count) * tileWidth
            + CGFloat(max(0, orderedIndices.count - 1)) * tileSpacing

        return VStack(spacing: 10) {
            HStack(spacing: 4) {
                if hasMoreLeft {
                    Image(systemName: "chevron.compact.left")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.tertiary)
                }

                HStack(spacing: tileSpacing) {
                    ForEach(orderedIndices, id: \.self) { idx in
                        windowTile(model.items[idx], idx: idx)
                    }
                }

                if hasMoreRight {
                    Image(systemName: "chevron.compact.right")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
            }

            captionRow
                .frame(width: max(220, stripWidth))
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, 13)
    }

    private func windowTile(_ item: HUDWindowItem, idx: Int) -> some View {
        let selected = idx == model.selectedIndex
        let isOrigin = idx == model.originIndex
        let isCancel = model.isScrubbing && isOrigin

        return VStack(spacing: 5) {
            Group {
                if let icon = item.icon {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                } else {
                    Image(systemName: "macwindow")
                        .resizable()
                        .scaledToFit()
                        .padding(7)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 48, height: 48)
            .shadow(color: .black.opacity(selected ? 0.28 : 0.08),
                    radius: selected ? 8 : 2,
                    x: 0,
                    y: selected ? 4 : 1)
            .scaleEffect(selected ? 1.07 : 0.92)
            .offset(y: selected ? -1.5 : 0)
            .opacity(selected ? 1.0 : 0.72)

            // Как точка активного приложения в Dock — только у исходного окна.
            Circle()
                .fill(isOrigin ? Color.primary.opacity(selected ? 0.55 : 0.35) : Color.clear)
                .frame(width: 4, height: 4)
        }
        .frame(width: tileWidth)
        .padding(.top, 9)
        .padding(.bottom, 6)
        .background {
            if selected {
                SelectionLensView(isCancel: isCancel)
                    .matchedGeometryEffect(id: "selection", in: selectionNS)
            }
        }
        .animation(.spring(duration: 0.20, bounce: 0.20), value: model.selectedIndex)
    }

    private var captionRow: some View {
        HStack(spacing: 6) {
            if model.isScrubbing && model.selectedIndex == model.originIndex,
               model.originIndex >= 0 && model.originIndex < model.items.count {
                let currentName = model.items[model.originIndex].appName
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(L10n.stayIn(currentName))
                    .font(.system(size: 12.5, weight: .medium))
                    .tracking(-0.1)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else if model.selectedIndex >= 0 && model.selectedIndex < model.items.count {
                let item = model.items[model.selectedIndex]
                Text(item.appName)
                    .font(.system(size: 13, weight: .semibold))
                    .tracking(-0.15)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .layoutPriority(2)

                if item.title != item.appName && !item.title.isEmpty {
                    Text("·")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.tertiary)
                    Text(item.title)
                        .font(.system(size: 12.5, weight: .regular))
                        .tracking(-0.1)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .contentTransition(.opacity)
                }
            }

            Spacer(minLength: 6)

            if model.items.count > 1 {
                Text("\(model.selectedIndex + 1) / \(model.items.count)")
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .contentTransition(.numericText())
                    .layoutPriority(1)
            }
        }
        .padding(.horizontal, 4)
        .animation(.easeOut(duration: 0.12), value: model.selectedIndex)
    }

    private func visibleRange() -> Range<Int> {
        let total = model.items.count
        let limit = max(3, model.maxVisible)
        guard total > limit else { return 0..<total }
        let half = limit / 2
        let clampedSelected = max(0, min(total - 1, model.selectedIndex))
        let start = max(0, min(total - limit, clampedSelected - half))
        return start..<(start + limit)
    }
}

// MARK: - HUD Controller (Нативный NSGlassEffectView + внешняя мягкая тень + 120 Гц CASpringAnimation)

/// Панель снизу экрана: нативный macOS 26+ Liquid Glass (NSGlassEffectView) с пружинной кинетикой.
final class HUD {
    static let shared = HUD()

    private let model = HUDModel()
    private var panel: NSPanel?
    private var rootContainer: NSView?
    private var animatedGroup: NSView?
    private var shadowLayer: CALayer?
    private var shadowMaskLayer: CAShapeLayer?
    private var rimLayer: CAShapeLayer?
    private var glassHostView: NSView?
    private var hostingView: NSHostingView<HUDContentView>?

    private var hideWork: DispatchWorkItem?
    private var orderOutWork: DispatchWorkItem?
    private var presentToken: UInt64 = 0
    private var isHiding = false
    private var lastContentSignature = ""
    private var lastVisibleFrame: NSRect = .zero
    private var currentGlassSize = CGSize(width: 240, height: 42)

    // Невидимый воздушный запас вокруг стекла для пружин scale/offset/rubber-band и внешней тени.
    private let padX: CGFloat = HUDLayout.padX
    private let padY: CGFloat = HUDLayout.padY

    /// Показывает или обновляет интерактивный скраббер окон.
    /// `edgeBump`: -1 (упёрлись слева), +1 (упёрлись справа), 0 (без упора).
    func showScrubber(windows: [TrackedWindow], selectedIndex: Int, originIndex: Int,
                      reversed: Bool, isScrubbing: Bool, edgeBump: Int = 0) {
        ensureViews()
        let sameList = model.items.count == windows.count &&
            zip(model.items, windows).allSatisfy { $0.id == $1.id }
        let wasScrubber = !model.items.isEmpty
        let wasVisible = (panel?.isVisible ?? false) && !isHiding

        if !sameList {
            model.items = windows.map {
                HUDWindowItem(id: $0.id, icon: $0.app?.icon, appName: $0.appName, title: $0.title)
            }
        }
        model.action = nil
        model.originIndex = originIndex
        model.reversed = reversed
        model.isScrubbing = isScrubbing

        if wasVisible && wasScrubber && sameList {
            withAnimation(.spring(duration: 0.20, bounce: 0.20)) {
                model.selectedIndex = selectedIndex
            }
        } else {
            model.selectedIndex = selectedIndex
        }

        let screen = activeScreen()
        let maxVisible = HUDLayout.maxVisibleTiles(forVisibleWidth: screen?.visibleFrame.width ?? 1440)
        model.maxVisible = maxVisible

        let visibleCount = min(windows.count, maxVisible)
        let sig = "scrubber:\(visibleCount):\(windows.count > maxVisible):\(maxVisible)"
        present(
            autoHideDelay: isScrubbing ? nil : 0.62,
            signature: sig,
            isPill: false,
            entryTX: 0,
            entryTY: -16,
            entryScale: 0.90
        )

        if edgeBump != 0 {
            animateSpringImpulse(tx: CGFloat(edgeBump) * 9.0, ty: 0, scale: 1.0)
        } else if !isScrubbing && wasScrubber && wasVisible {
            animateSpringImpulse(tx: 0, ty: 0, scale: 0.97)
        }
    }

    func showAction(_ action: HUDActionStyle) {
        ensureViews()
        let wasVisible = (panel?.isVisible ?? false) && !isHiding
        model.items = []
        model.isScrubbing = false
        model.action = action

        let entryTX: CGFloat
        let entryTY: CGFloat
        let entryScale: CGFloat
        switch action {
        case .copy:
            entryTX = 0; entryTY = -10; entryScale = 1.07
        case .paste, .pasteNewLine:
            entryTX = 0; entryTY = -12; entryScale = 0.86
        case .tabNext:
            entryTX = -16; entryTY = -8; entryScale = 0.92
        case .tabPrev:
            entryTX = 16; entryTY = -8; entryScale = 0.92
        case .info:
            entryTX = 0; entryTY = -12; entryScale = 0.90
        }

        let sig = "action:\(action.title):\(action.symbol)"
        present(
            autoHideDelay: 0.72,
            signature: sig,
            isPill: true,
            entryTX: entryTX,
            entryTY: entryTY,
            entryScale: entryScale
        )

        if wasVisible {
            switch action {
            case .copy: animateSpringImpulse(tx: 0, ty: 0, scale: 0.93)
            case .paste, .pasteNewLine: animateSpringImpulse(tx: 0, ty: 0, scale: 1.06)
            case .tabNext: animateSpringImpulse(tx: 10, ty: 0, scale: 1.0)
            case .tabPrev: animateSpringImpulse(tx: -10, ty: 0, scale: 1.0)
            case .info: break
            }
        }
    }

    func showMessage(_ text: String) {
        showAction(.info(text))
    }

    func hide() {
        hideWork?.cancel()
        hideWork = nil
        orderOutWork?.cancel()
        orderOutWork = nil
        guard let panel, panel.isVisible, let groupLayer = animatedGroup?.layer else { return }

        isHiding = true
        presentToken &+= 1
        let token = presentToken

        let currentTransform = groupLayer.presentation()?.transform ?? groupLayer.transform
        let currentOpacity = groupLayer.presentation()?.opacity ?? groupLayer.opacity
        let targetTransform = centeredTransform(tx: 0, ty: -10, scale: 0.92, in: currentGlassSize)

        let move = CABasicAnimation(keyPath: "transform")
        move.fromValue = NSValue(caTransform3D: currentTransform)
        move.toValue = NSValue(caTransform3D: targetTransform)
        move.duration = 0.16
        move.timingFunction = CAMediaTimingFunction(name: .easeIn)

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = currentOpacity
        fade.toValue = Float(0.0)
        fade.duration = 0.15
        fade.timingFunction = CAMediaTimingFunction(name: .easeIn)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        groupLayer.transform = targetTransform
        groupLayer.opacity = 0.0
        CATransaction.commit()

        groupLayer.add(move, forKey: "hudTransform")
        groupLayer.add(fade, forKey: "hudOpacity")

        let out = DispatchWorkItem { [weak self] in
            guard let self, self.presentToken == token else { return }
            self.isHiding = false
            self.panel?.orderOut(nil)
            self.lastContentSignature = ""
        }
        orderOutWork = out
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.17, execute: out)
    }

    // MARK: - Private Presentation & Core Animation Springs

    private func present(autoHideDelay: Double?, signature: String, isPill: Bool,
                         entryTX: CGFloat, entryTY: CGFloat, entryScale: CGFloat) {
        guard let panel, let groupLayer = animatedGroup?.layer else { return }

        let wasVisible = panel.isVisible
        let wasHiding = isHiding

        hideWork?.cancel()
        hideWork = nil
        orderOutWork?.cancel()
        orderOutWork = nil
        isHiding = false
        presentToken &+= 1
        let token = presentToken

        let currentVisible = activeScreen()?.visibleFrame ?? .zero
        let needsLayout = !wasVisible || signature != lastContentSignature || currentVisible != lastVisibleFrame
        if needsLayout {
            lastContentSignature = signature
            lastVisibleFrame = currentVisible
            layoutPanel(isPill: isPill)
        }

        if !wasVisible || wasHiding {
            let startTransform: CATransform3D
            let startOpacity: Float
            if wasHiding, let pres = groupLayer.presentation() {
                startTransform = pres.transform
                startOpacity = pres.opacity
            } else {
                startTransform = centeredTransform(tx: entryTX, ty: entryTY, scale: entryScale, in: currentGlassSize)
                startOpacity = 0.0
            }

            groupLayer.removeAllAnimations()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            groupLayer.transform = CATransform3DIdentity
            groupLayer.opacity = 1.0
            CATransaction.commit()

            panel.alphaValue = 1.0
            panel.orderFrontRegardless()

            let spring = CASpringAnimation(keyPath: "transform")
            spring.fromValue = NSValue(caTransform3D: startTransform)
            spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            spring.mass = 1.0
            spring.stiffness = 460
            spring.damping = 28
            spring.initialVelocity = 2.0
            spring.duration = spring.settlingDuration

            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = startOpacity
            fade.toValue = Float(1.0)
            fade.duration = 0.13
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)

            groupLayer.add(spring, forKey: "hudTransform")
            groupLayer.add(fade, forKey: "hudOpacity")
        }

        if let delay = autoHideDelay {
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.presentToken == token else { return }
                self.hide()
            }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    private func animateSpringImpulse(tx: CGFloat, ty: CGFloat, scale: CGFloat) {
        guard let groupLayer = animatedGroup?.layer else { return }
        let peak = centeredTransform(tx: tx, ty: ty, scale: scale, in: currentGlassSize)

        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = NSValue(caTransform3D: peak)
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        spring.mass = 1.0
        spring.stiffness = 520
        spring.damping = 22
        spring.initialVelocity = 1.5
        spring.duration = spring.settlingDuration

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        groupLayer.transform = CATransform3DIdentity
        CATransaction.commit()

        groupLayer.add(spring, forKey: "hudTransform")
    }

    private func activeScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    }

    private func layoutPanel(isPill: Bool) {
        guard let panel, let rootContainer, let animatedGroup,
              let glassHostView, let hostingView else { return }

        let screen = activeScreen()
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let screenFrame = screen?.frame ?? visible
        let maxAvailableWidth = max(240, visible.width - 32)

        if !isPill {
            model.maxVisible = HUDLayout.maxVisibleTiles(forVisibleWidth: visible.width)
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hostingView.frame = NSRect(origin: .zero, size: CGSize(width: maxAvailableWidth, height: 220))
        CATransaction.commit()

        hostingView.rootView = HUDContentView(model: model)
        hostingView.invalidateIntrinsicContentSize()
        hostingView.layoutSubtreeIfNeeded()

        let intrinsic = hostingView.intrinsicContentSize
        let fitting = hostingView.fittingSize
        var contentSize = CGSize(
            width: max(intrinsic.width.isFinite && intrinsic.width > 0 ? intrinsic.width : 0, fitting.width),
            height: max(intrinsic.height.isFinite && intrinsic.height > 0 ? intrinsic.height : 0, fitting.height)
        )

        if isPill {
            let title = model.action?.title ?? ""
            let guaranteed = HUDLayout.guaranteedPillSize(for: title, maxWidth: maxAvailableWidth)
            contentSize.width = min(maxAvailableWidth, max(contentSize.width, guaranteed.width))
            contentSize.height = max(contentSize.height, guaranteed.height)
        } else {
            let visibleCount = min(max(model.items.count, 1), model.maxVisible)
            let guaranteed = HUDLayout.guaranteedScrubberSize(
                visibleCount: visibleCount,
                hasOverflow: model.items.count > model.maxVisible,
                maxWidth: maxAvailableWidth
            )
            contentSize.width = min(maxAvailableWidth, max(contentSize.width, guaranteed.width))
            contentSize.height = max(contentSize.height, guaranteed.height)
        }

        contentSize.width = ceil(contentSize.width)
        contentSize.height = ceil(contentSize.height)
        currentGlassSize = contentSize

        let rect = HUDLayout.panelFrame(contentSize: contentSize, screenFrame: screenFrame, visibleFrame: visible)
        panel.setFrame(rect, display: true)
        let panelSize = rect.size

        rootContainer.frame = NSRect(origin: .zero, size: panelSize)

        let radius: CGFloat = isPill ? round(contentSize.height / 2) : 26
        let bounds = CGRect(origin: .zero, size: contentSize)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        animatedGroup.frame = NSRect(x: padX, y: padY, width: contentSize.width, height: contentSize.height)
        glassHostView.frame = bounds
        hostingView.frame = bounds
        hostingView.layoutSubtreeIfNeeded()

        if #available(macOS 26.0, *), let gv = glassHostView as? NSGlassEffectView {
            gv.cornerRadius = radius
        } else {
            glassHostView.layer?.cornerRadius = radius
        }

        // Внешняя объёмная тень строго по контуру стекла, с evenOdd-вырезом внутри положительных координат shadowLayer.bounds.
        if let shadowLayer, let shadowMaskLayer {
            let shadowFrame = CGRect(x: -padX, y: -padY, width: contentSize.width + padX * 2, height: contentSize.height + padY * 2)
            let shadowBounds = CGRect(origin: .zero, size: shadowFrame.size)
            let innerRect = CGRect(x: padX, y: padY, width: contentSize.width, height: contentSize.height)
            let innerPath = CGPath(roundedRect: innerRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            shadowLayer.frame = shadowFrame
            shadowLayer.shadowPath = innerPath
            shadowMaskLayer.frame = shadowBounds
            let cutout = CGMutablePath()
            cutout.addRect(shadowBounds)
            cutout.addPath(innerPath)
            shadowMaskLayer.path = cutout
            shadowLayer.mask = shadowMaskLayer
        }

        // Деликатная стеклянная кромка (0.5 pt hairline rim) для чёткого силуэта на любом фоне.
        if let rimLayer {
            rimLayer.frame = bounds
            rimLayer.path = CGPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25),
                                   cornerWidth: max(0, radius - 0.25),
                                   cornerHeight: max(0, radius - 0.25),
                                   transform: nil)
            let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            rimLayer.strokeColor = (isDark ? NSColor.white.withAlphaComponent(0.18) : NSColor.black.withAlphaComponent(0.08)).cgColor
        }
        CATransaction.commit()
    }

    private func centeredTransform(tx: CGFloat, ty: CGFloat, scale: CGFloat, in size: CGSize) -> CATransform3D {
        let cx = size.width / 2
        let cy = size.height / 2
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, cx + tx, cy + ty, 0)
        t = CATransform3DScale(t, scale, scale, 1)
        t = CATransform3DTranslate(t, -cx, -cy, 0)
        return t
    }

    private func ensureViews() {
        guard panel == nil else { return }

        let initialRect = NSRect(x: 0, y: 0, width: 320, height: 110)
        let p = NSPanel(contentRect: initialRect,
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .statusBar
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let root = NSView(frame: NSRect(origin: .zero, size: initialRect.size))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.clear.cgColor

        let group = NSView(frame: NSRect(x: padX, y: padY, width: 200, height: 42))
        group.wantsLayer = true
        group.layer?.masksToBounds = false

        // Слой внешней мягкой тени под стеклом.
        let sLayer = CALayer()
        sLayer.zPosition = -1
        sLayer.shadowColor = NSColor.black.cgColor
        sLayer.shadowOpacity = 0.22
        sLayer.shadowRadius = 20
        sLayer.shadowOffset = CGSize(width: 0, height: -8)
        let sMask = CAShapeLayer()
        sMask.fillRule = .evenOdd
        sLayer.mask = sMask
        group.layer?.addSublayer(sLayer)

        let hosting = NSHostingView(rootView: HUDContentView(model: model))
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]

        let glass: NSView
        var nativeGlass = false
        if #available(macOS 26.0, *) {
            let gv = NSGlassEffectView(frame: NSRect(origin: .zero, size: group.bounds.size))
            gv.style = .regular
            gv.cornerRadius = 26
            gv.contentView = hosting
            gv.wantsLayer = true
            glass = gv
            nativeGlass = true
        } else {
            let vef = NSVisualEffectView(frame: NSRect(origin: .zero, size: group.bounds.size))
            vef.material = .hudWindow
            vef.blendingMode = .behindWindow
            vef.state = .active
            vef.wantsLayer = true
            vef.layer?.masksToBounds = true
            vef.layer?.cornerRadius = 26
            vef.addSubview(hosting)
            glass = vef
        }
        group.addSubview(glass)

        // Тончайший ободок поверх стекла (0.5 pt).
        let rim = CAShapeLayer()
        rim.zPosition = 10
        rim.fillColor = nil
        rim.lineWidth = 0.5
        group.layer?.addSublayer(rim)

        root.addSubview(group)
        p.contentView = root

        self.panel = p
        self.rootContainer = root
        self.animatedGroup = group
        self.shadowLayer = sLayer
        self.shadowMaskLayer = sMask
        self.rimLayer = rim
        self.glassHostView = glass
        self.hostingView = hosting
        ThumbBarLog.shared.log("HUD", "initialized nativeGlass=\(nativeGlass)")
    }
}
