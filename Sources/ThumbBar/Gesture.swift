import Foundation
import MTBridge
import os
import simd

struct TouchPoint: Hashable {
    let id: Int32
    let x: Float
    let y: Float
    let stage: Int32
    let zTotal: Float
    let zDensity: Float
    let majorAxis: Float
    let minorAxis: Float
    let angle: Float
}

enum SwipeDirection: String {
    case left, right
}

/// События интерактивного скраббера окон большим пальцем:
/// быстрый флик даёт update(±1) → commit(±1), удержание и скольжение даёт update(±2, ±3, …) → commit(k).
enum ThumbScrubEvent: Equatable {
    case update(Int)
    case commit(Int)
    case cancel
}

enum TabDirection: String, Equatable {
    case prev, next
}

enum ThumbAnchorAction: Equatable {
    case copyPaste(ForceClickAction)
    case tab(TabDirection)
}

/// Что делать с событиями прокрутки, которые система генерирует из тех же касаний.
enum SuppressMode: String, Sendable {
    /// Ничего не трогаем.
    case off
    /// Жест в процессе: глотаем все scroll-события.
    case active
    /// Жест закончился: глотаем «хвост» (ended / инерцию) до начала следующей прокрутки.
    case tail
}

/// Что делать с движением курсора (mouseMoved) во время 1-пальцевого свайпа большим пальцем.
enum CursorSuppressMode: String, Sendable {
    /// Курсор двигается свободно.
    case off
    /// Большой палец в нижней зоне: придерживаем курсор, пока решаем — это свайп или выход вверх.
    case hold
    /// Свайп сработал: держим курсор замороженным до отрыва большого пальца.
    case suppress
}

/// Распознаёт горизонтальный свайп двумя пальцами, начатый у нижнего края трекпада.
/// Работает целиком в потоке мультитача (используется в режиме windowSwipeMode == .twoFingers).
final class EdgeSwipeRecognizer {
    enum Phase: String {
        case idle, tracking, fired
    }

    private struct TouchInfo {
        let start: SIMD2<Float>
        let startTime: Double
        var last: SIMD2<Float>
    }

    private(set) var phase: Phase = .idle
    private var infos: [Int32: TouchInfo] = [:]
    /// Касания, уже использованные (или отклонённые) для жеста — до отрыва больше не рассматриваются.
    private var consumed: Set<Int32> = []
    private var pair: (Int32, Int32)?

    var onSwipe: ((SwipeDirection) -> Void)?
    var onThumbScrub: ((ThumbScrubEvent) -> Void)?
    var onMode: ((SuppressMode) -> Void)?

    private let restingTime = 0.35
    private let restingDistance: Float = 0.02
    private let pairWindow = 0.3

    func process(_ touches: [TouchPoint], timestamp: Double, config: GestureConfig = Settings.shared.gesture) {
        guard config.windowSwitchEnabled && config.windowSwipeMode == .twoFingers && config.windowSwitchAllowed else {
            if phase != .idle {
                phase = .idle
                pair = nil
                onMode?(.off)
            }
            infos.removeAll(keepingCapacity: true)
            consumed.removeAll(keepingCapacity: true)
            return
        }

        let down = touches.filter { $0.stage == 3 || $0.stage == 4 }
        let ids = Set(down.map(\.id))

        infos = infos.filter { ids.contains($0.key) }
        consumed.formIntersection(ids)
        for t in down {
            let p = SIMD2(t.x, t.y)
            if infos[t.id] == nil {
                infos[t.id] = TouchInfo(start: p, startTime: timestamp, last: p)
            } else {
                infos[t.id]?.last = p
            }
        }

        if down.isEmpty {
            if phase != .idle { onMode?(.tail) }
            phase = .idle
            pair = nil
            return
        }

        switch phase {
        case .idle:
            tryBeginPair(down, timestamp: timestamp, config: config)

        case .tracking, .fired:
            guard let (a, b) = pair, ids.contains(a), ids.contains(b) else {
                // Один из пальцев пары оторвался.
                endPair(mode: .tail)
                return
            }
            // Добавился ещё один движущийся палец — вероятно, системный жест 3+ пальцами.
            let extra = down.filter { $0.id != a && $0.id != b && !isResting($0.id, timestamp) }
            if !extra.isEmpty {
                endPair(mode: .off)
                return
            }
            guard phase == .tracking else { return }

            let d0 = delta(a, config), d1 = delta(b, config)
            let avg = (d0 + d1) / 2
            if abs(avg.y) > config.verticalCancel && abs(avg.y) > abs(avg.x) {
                // Это прокрутка, а не наш жест — отпускаем.
                endPair(mode: .off)
            } else if abs(avg.x) >= config.triggerDistance,
                      abs(avg.x) > abs(avg.y) * 1.5,
                      (d0.x > 0) == (d1.x > 0),
                      min(abs(d0.x), abs(d1.x)) > config.triggerDistance * 0.5 {
                phase = .fired
                onSwipe?(avg.x > 0 ? .right : .left)
            }
        }
    }

    private func tryBeginPair(_ down: [TouchPoint], timestamp: Double, config: GestureConfig) {
        let active = down.filter { !consumed.contains($0.id) && !isResting($0.id, timestamp) }
        guard active.count == 2,
              let i0 = infos[active[0].id], let i1 = infos[active[1].id],
              i0.start.y < config.zoneHeight, i1.start.y < config.zoneHeight,
              abs(i0.startTime - i1.startTime) < pairWindow,
              simd_length(i0.last - i0.start) < 0.03,
              simd_length(i1.last - i1.start) < 0.03
        else { return }
        pair = (active[0].id, active[1].id)
        phase = .tracking
        onMode?(.active)
    }

    private func endPair(mode: SuppressMode) {
        if let (a, b) = pair {
            consumed.insert(a)
            consumed.insert(b)
        }
        pair = nil
        phase = .idle
        onMode?(mode)
    }

    private func delta(_ id: Int32, _ config: GestureConfig) -> SIMD2<Float> {
        guard let info = infos[id] else { return .zero }
        let d = info.last - info.start
        return SIMD2(d.x, d.y * config.aspect)
    }

    /// Палец, который лежит неподвижно (например, большой палец у края), в жесте не участвует.
    private func isResting(_ id: Int32, _ now: Double) -> Bool {
        guard let info = infos[id] else { return false }
        return now - info.startTime > restingTime && simd_length(info.last - info.start) < restingDistance
    }
}

/// Распознаёт боковой свайп и интерактивный скраббер окон большим пальцем у нижней кромки (home bar).
/// - Быстрый флик (махнул и отпустил): мгновенный шаг ±1 на предыдущее окно.
/// - Ведение пальца дальше без отрыва: выбор 2-го, 3-го, … окна в визуальной ленте; возврат к старту (0) — отмена.
/// Используется в режиме windowSwipeMode == .thumb.
struct ThumbEdgeSwipeRecognizer {
    enum Phase: String {
        case idle, tracking, scrubbing, rejected
    }

    private(set) var phase: Phase = .idle
    private var thumbID: Int32?
    private var origin = SIMD2<Float>.zero
    private var moveStartTime: Double?
    private var scrubStartTime = 0.0
    private var currentStep = 0

    /// Максимальное время от начала заметного сдвига (1.2% ширины) до входа в скраббер — отсекает медленное сползание.
    private let maxFlickDuration = 0.35
    private let motionStartThreshold: Float = 0.012
    /// Первые 80 мс после входа в скраббер не перепрыгиваем дальше ±1, чтобы размашистый быстрый флик не перелетал на 2 окна.
    private let scrubSettleDelay = 0.08

    mutating func process(_ touches: [TouchPoint], timestamp: Double,
                          config: GestureConfig, debug: Bool = false) -> (event: ThumbScrubEvent?, cursor: CursorSuppressMode) {
        guard config.windowSwitchEnabled && config.windowSwipeMode == .thumb && config.windowSwitchAllowed else {
            let wasScrubbing = (phase == .scrubbing)
            reset()
            return (wasScrubbing ? .cancel : nil, .off)
        }

        let down = touches.filter { ($0.stage == 3 || $0.stage == 4) && !config.isPalm($0) }

        // В режиме скраббера следим именно за thumbID: отрыв большого пальца (даже если в этом кадре
        // уже коснулся другой палец) фиксирует выбор; случайное касание 2-го пальца скраббер не ломает.
        if phase == .scrubbing {
            guard let tid = thumbID, let t = down.first(where: { $0.id == tid }) else {
                let finalStep = currentStep
                reset()
                ThumbBarLog.shared.log("THUMB", "COMMIT step=\(finalStep)")
                return (.commit(finalStep), .off)
            }

            if timestamp < scrubStartTime { scrubStartTime = timestamp }
            let dx = t.x - origin.x
            let allowMultiStep = (timestamp - scrubStartTime) >= scrubSettleDelay
            let nextStep = computeStep(dx: dx, current: currentStep,
                                       trigger: config.triggerDistance,
                                       step: config.scrubStep,
                                       allowMultiStep: allowMultiStep)
            if nextStep != currentStep {
                currentStep = nextStep
                if debug {
                    ThumbBarLog.shared.log("THUMB", String(format: "SCRUB step=%d dx=%.3f", nextStep, dx))
                }
                return (.update(nextStep), .suppress)
            }
            return (nil, .suppress)
        }

        if down.isEmpty {
            reset()
            return (nil, .off)
        }

        if down.count > 1 {
            // Одновременно есть другие пальцы (курсор, скролл, клик, вкладки или сведение).
            // Не мешаем курсору и сбрасываем текущую попытку свайпа.
            phase = .idle
            thumbID = nil
            moveStartTime = nil
            return (nil, .off)
        }

        let t = down[0]
        let pos = SIMD2(t.x, t.y)

        if let id = thumbID, id != t.id {
            // Палец сменился без пустого кадра.
            phase = .idle
            thumbID = nil
            moveStartTime = nil
        }

        switch phase {
        case .idle:
            thumbID = t.id
            if config.isInThumbZone(t) {
                origin = pos
                moveStartTime = nil
                phase = .tracking
                return (nil, .hold)
            } else {
                phase = .rejected
                return (nil, .off)
            }

        case .tracking:
            let dx = pos.x - origin.x
            let dy = (pos.y - origin.y) * config.aspect

            // Пользователь ведёт палец вверх в основную рабочую зону — отпускаем курсор.
            if pos.y > config.zoneHeight + 0.08 || (dy > config.verticalCancel && abs(dy) > abs(dx)) {
                phase = .rejected
                if debug {
                    ThumbBarLog.shared.log("THUMB", String(format: "cancel up y=%.2f dx=%.3f dy=%.3f", pos.y, dx, dy))
                }
                return (nil, .off)
            }

            // Отслеживаем начало реального сдвига: долго лежать неподвижно можно, но сам мах должен быть быстрым.
            if moveStartTime == nil && abs(dx) >= motionStartThreshold {
                moveStartTime = timestamp
            }
            if let started = moveStartTime {
                if timestamp < started {
                    moveStartTime = timestamp
                } else if timestamp - started > maxFlickDuration {
                    phase = .rejected
                    if debug {
                        ThumbBarLog.shared.log("THUMB", String(format: "cancel slow drift dur=%.3f dx=%.3f", timestamp - started, dx))
                    }
                    return (nil, .off)
                }
            }

            // Большой палец ходит по лёгкой дуге (adduction-abduction), поэтому допуск по dy мягче (1.15).
            if abs(dx) >= config.triggerDistance && abs(dx) > abs(dy) * 1.15 {
                phase = .scrubbing
                scrubStartTime = timestamp
                currentStep = dx > 0 ? 1 : -1
                let dir: SwipeDirection = dx > 0 ? .right : .left
                let ratio = t.minorAxis > 0.01 ? t.majorAxis / t.minorAxis : 0
                let dur = moveStartTime.map { timestamp - $0 } ?? 0
                ThumbBarLog.shared.log("THUMB", String(format: "SCRUB_START %@ xy=%.2f,%.2f dx=%.3f dy=%.3f dur=%.3f maj=%.1f min=%.1f rat=%.2f ang=%.2f",
                                                      dir.rawValue, t.x, t.y, dx, dy, dur, t.majorAxis, t.minorAxis, ratio, t.angle))
                return (.update(currentStep), .suppress)
            }

            return (nil, .hold)

        case .scrubbing:
            return (nil, .suppress)

        case .rejected:
            return (nil, .off)
        }
    }

    private func computeStep(dx: Float, current: Int, trigger: Float, step: Float, allowMultiStep: Bool) -> Int {
        let safeStep = max(step, 0.025)
        let hyst = min(safeStep * 0.25, 0.015)
        let cancelThreshold = trigger * 0.45

        var s = current
        // Движение вправо (увеличение шага).
        while true {
            let next = s + 1
            let needed: Float
            if next <= 0 {
                // Возврат с отрицательных шагов к нулю.
                needed = next == 0 ? -cancelThreshold : -(trigger + Float(-s - 1) * safeStep - hyst)
            } else {
                if !allowMultiStep && next > 1 { break }
                needed = trigger + Float(next - 1) * safeStep
            }
            if dx >= needed {
                s = next
            } else {
                break
            }
        }
        // Движение влево (уменьшение шага).
        while true {
            let prev = s - 1
            let needed: Float
            if prev >= 0 {
                // Возврат с положительных шагов к нулю.
                needed = prev == 0 ? cancelThreshold : (trigger + Float(s - 1) * safeStep - hyst)
            } else {
                if !allowMultiStep && prev < -1 { break }
                needed = -(trigger + Float(-prev - 1) * safeStep)
            }
            if dx <= needed {
                s = prev
            } else {
                break
            }
        }
        return s
    }

    private mutating func reset() {
        phase = .idle
        thumbID = nil
        moveStartTime = nil
        scrubStartTime = 0
        currentStep = 0
    }
}

/// Вариант 1 («Большой + клик»):
/// проверяет в момент реального физического клика (leftMouseDown / rightMouseDown),
/// стоит ли большой палец в нижней полосе (home bar), а выше (с вертикальным зазором >= 24%) — 1 или 2 пальца:
/// - 1 палец сверху → Copy (Cmd+C)
/// - 2 пальца сверху → Paste (Cmd+V)
enum ThumbClickEvaluator {
    static let minVerticalGap: Float = 0.24

    static func evaluate(downTouches: [TouchPoint], config: GestureConfig) -> ForceClickAction? {
        guard config.copyPasteMode == .thumbClick && config.copyPasteAllowed else { return nil }
        let fingers = downTouches.filter { !config.isPalm($0) }
        let bottom = fingers.filter { config.isInThumbAnchorZone($0) }
        let upper = fingers.filter { $0.y >= config.zoneHeight }

        guard bottom.count == 1, upper.count == 1 || upper.count == 2 else { return nil }
        let thumb = bottom[0]
        guard upper.allSatisfy({ $0.y - thumb.y >= minVerticalGap }) else { return nil }
        return upper.count == 1 ? .copy : .paste
    }
}

/// Проверяет 3-пальцевый физический клик для среднего клика (Middle Click).
/// Не срабатывает в режиме Force Press (где 3-пальцевый клик занят вставкой)
/// и уступает приоритет ThumbClick Paste (если большой палец в нижней полосе, а 2 — далеко выше).
enum MiddleClickEvaluator {
    static func shouldHandlePhysicalClick(downTouches: [TouchPoint], config: GestureConfig) -> Bool {
        guard config.middleClickEnabled && config.middleClickAllowed else { return false }
        guard config.copyPasteMode != .forcePress else { return false }
        let fingers = downTouches.filter { !config.isPalm($0) }
        guard fingers.count == 3 else { return false }
        // Если активен «Большой + клик» и раскладка совпадает с Paste — уступаем ему.
        if ThumbClickEvaluator.evaluate(downTouches: fingers, config: config) != nil {
            return false
        }
        return true
    }
}

/// Распознаёт быстрый 3-пальцевый тап (лёгкое касание без сдвига) для среднего клика (Middle Click).
/// Игнорирует 3-пальцевые свайпы (Spaces / Mission Control) и 4-пальцевые жесты.
struct ThreeFingerTapRecognizer {
    private var starts: [Int32: SIMD2<Float>] = [:]
    private var burstStart: Double?
    private var maxFingers = 0
    private var invalid = false
    private var lastFireTime = -Double.infinity

    private let maxDuration = 0.28
    private let maxMove: Float = 0.028
    private let cooldown = 0.20

    mutating func cancelForPhysicalClick() {
        if burstStart != nil {
            invalid = true
        }
    }

    mutating func process(_ touches: [TouchPoint], timestamp: Double,
                          config: GestureConfig, debug: Bool = false) -> Bool {
        // После сна/перезапуска MTDevice аппаратный timestamp может сброситься к нулю.
        if timestamp < lastFireTime {
            lastFireTime = -Double.infinity
        }

        guard config.middleClickEnabled && config.middleClickAllowed else {
            reset()
            return false
        }

        let down = touches.filter { ($0.stage == 3 || $0.stage == 4) && !config.isPalm($0) }

        if down.isEmpty {
            defer { reset() }
            guard let start = burstStart, !invalid, maxFingers == 3 else { return false }
            let dur = timestamp - start
            guard dur >= 0, dur <= maxDuration, timestamp - lastFireTime >= cooldown else { return false }
            lastFireTime = timestamp
            ThumbBarLog.shared.log("MCLICK", String(format: "FIRE tap dur=%.3f", dur))
            return true
        }

        if burstStart == nil {
            burstStart = timestamp
            maxFingers = 0
            invalid = false
            starts.removeAll(keepingCapacity: true)
        } else if let start = burstStart, timestamp < start {
            burstStart = timestamp
        }

        if down.count > 3 {
            invalid = true
        }
        maxFingers = max(maxFingers, down.count)

        if let start = burstStart, timestamp - start > maxDuration {
            invalid = true
        }

        for t in down {
            let p = SIMD2(t.x, t.y)
            if let s = starts[t.id] {
                if simd_length(p - s) > maxMove {
                    invalid = true
                }
            } else {
                starts[t.id] = p
            }
        }

        return false
    }

    private mutating func reset() {
        starts.removeAll(keepingCapacity: true)
        burstStart = nil
        maxFingers = 0
        invalid = false
    }
}

/// Якорный распознаватель «Большой палец в нижней полосе + движение верхнего пальца (или двух) выше»:
/// - 1 палец сверху: сведение к большому → Copy (Cmd+C), разведение от большого → Paste (Cmd+V),
///   горизонтальный свайп ⬅️➡️ → предыдущая / следующая вкладка
/// - 2 пальца сверху: разведение вверх от большого → Paste с новой строки (Shift+Enter → Cmd+V)
/// Блокирует системный pinch-to-zoom, прокрутку и движение курсора на время жеста.
struct ThumbPinchRecognizer {
    enum Phase: String {
        case idle, tracking, fired, rejected
    }

    private struct Sample {
        let time: Double
        let pos: SIMD2<Float>
    }

    private struct FingerHist {
        let startTime: Double
        var samples: [Sample]
    }

    private(set) var phase: Phase = .idle
    private var fingerHistory: [Int32: FingerHist] = [:]
    private var thumbID: Int32?
    private var upperIDs: [Int32] = []
    private var thumbStart = SIMD2<Float>.zero
    private var upperStart = SIMD2<Float>.zero
    private var startDist: Float = 0
    private var radial = SIMD2<Float>.zero
    private var perp = SIMD2<Float>.zero
    private var moveStartTime: Double?
    private var lastFireTime = -Double.infinity

    private let minVerticalGap: Float = 0.24
    private let maxDuration = 0.65
    private let motionStartThreshold: Float = 0.012
    private let maxThumbMove: Float = 0.06
    private let recentBrushWindow = 0.09
    private let maxRecentIndexMove: Float = 0.028
    private let cooldown = 0.15

    private func phys(_ t: TouchPoint, _ aspect: Float) -> SIMD2<Float> {
        SIMD2(t.x, t.y * aspect)
    }

    private func physCenter(_ touches: [TouchPoint], _ aspect: Float) -> SIMD2<Float> {
        var sum = SIMD2<Float>.zero
        for t in touches { sum += phys(t, aspect) }
        return sum / Float(max(1, touches.count))
    }

    private func isActivelyBrushing(thumb: TouchPoint, upper: [TouchPoint], timestamp: Double, aspect: Float) -> (brushing: Bool, move: Float, dt: Double) {
        guard let thumbHist = fingerHistory[thumb.id] else { return (false, 0, 0) }
        let windowStart = timestamp - recentBrushWindow
        for u in upper {
            guard let idxHist = fingerHistory[u.id] else { continue }
            let dt = thumbHist.startTime - idxHist.startTime
            if dt > 0.04 {
                let curPos = phys(u, aspect)
                var recentMove: Float = 0
                for s in idxHist.samples where s.time >= windowStart {
                    recentMove = max(recentMove, simd_length(curPos - s.pos))
                }
                if recentMove > maxRecentIndexMove {
                    return (true, recentMove, dt)
                }
            }
        }
        return (false, 0, 0)
    }

    mutating func process(_ touches: [TouchPoint], timestamp: Double,
                          config: GestureConfig, debug: Bool = false) -> (action: ThumbAnchorAction?, suppressPinch: Bool) {
        // После сна/перезапуска MTDevice аппаратный timestamp может сброситься к нулю — не даём кулдауну зависнуть.
        if timestamp < lastFireTime {
            lastFireTime = -Double.infinity
        }

        let down = touches.filter { ($0.stage == 3 || $0.stage == 4) && !config.isPalm($0) }
        let ids = Set(down.map(\.id))
        fingerHistory = fingerHistory.filter { ids.contains($0.key) }
        let pruneBefore = timestamp - 0.14
        for t in down {
            let p = phys(t, config.aspect)
            if var h = fingerHistory[t.id], let lastTime = h.samples.last?.time, timestamp >= lastTime {
                h.samples.append(Sample(time: timestamp, pos: p))
                if h.samples.count > 2 {
                    h.samples.removeAll { $0.time < pruneBefore }
                    if h.samples.isEmpty {
                        h.samples.append(Sample(time: timestamp, pos: p))
                    }
                }
                fingerHistory[t.id] = h
            } else {
                fingerHistory[t.id] = FingerHist(startTime: timestamp, samples: [Sample(time: timestamp, pos: p)])
            }
        }

        let pinchEnabled = config.copyPasteMode == .thumbPinch && config.copyPasteAllowed
        let tabsEnabled = config.tabSwitchEnabled && config.tabSwitchAllowed

        guard pinchEnabled || tabsEnabled else {
            reset()
            return (nil, false)
        }

        // После срабатывания держим подавление скролла/зума, пока не оторвутся все ВЕРХНИЕ пальцы жеста:
        // - при 2-пальцевой вставке, даже если первым оторвался большой, оставшиеся 2 пальца не начнут скроллить;
        // - когда верхние оторваны, а большой остался на кромке — сразу готовы к следующему жесту (например, вкладки подряд).
        if phase == .fired {
            let anyUpperStillTouching = down.contains { upperIDs.contains($0.id) }
            if anyUpperStillTouching {
                return (nil, true)
            }
            reset()
            return (nil, false)
        }

        guard down.count == 2 || (pinchEnabled && down.count == 3) else {
            reset()
            return (nil, false)
        }

        switch phase {
        case .idle:
            let bottom = down.filter { config.isInThumbAnchorZone($0) }
            let upper = down.filter { $0.y >= config.zoneHeight }
            let expectedUpper = down.count - 1
            guard bottom.count == 1, upper.count == expectedUpper else { return (nil, false) }
            let thumb = bottom[0]
            guard upper.allSatisfy({ $0.y - thumb.y >= minVerticalGap }) else { return (nil, false) }

            // Анти-зацеп: отклоняем, только если большой палец коснулся ПОЗЖЕ верхнего(их)
            // и верхний прямо сейчас (за последние ~90 мс) активно вёл курсор.
            let brush = isActivelyBrushing(thumb: thumb, upper: upper, timestamp: timestamp, aspect: config.aspect)
            if brush.brushing {
                phase = .rejected
                if debug {
                    ThumbBarLog.shared.log("TPINCH", String(format: "reject activeMove=%.3f dt=%.3f", brush.move, brush.dt))
                }
                return (nil, false)
            }

            thumbID = thumb.id
            upperIDs = upper.map(\.id)
            thumbStart = phys(thumb, config.aspect)
            upperStart = physCenter(upper, config.aspect)
            let diff = upperStart - thumbStart
            startDist = simd_length(diff)
            guard startDist > 0.05 else { return (nil, false) }
            radial = diff / startDist
            perp = SIMD2(-radial.y, radial.x)
            moveStartTime = nil
            phase = .tracking
            return (nil, true)

        case .tracking:
            guard let tid = thumbID,
                  let thumb = down.first(where: { $0.id == tid })
            else {
                reset()
                return (nil, false)
            }

            // Плавный апгрейд 1 -> 2 верхних пальца (если средний палец коснулся на 20–60 мс позже указательного).
            if pinchEnabled && upperIDs.count == 1 && down.count == 3 {
                let upper = down.filter { $0.id != tid && $0.y >= config.zoneHeight }
                if upper.count == 2,
                   upper.contains(where: { $0.id == upperIDs[0] }),
                   upper.allSatisfy({ $0.y - thumb.y >= minVerticalGap }),
                   let existing = upper.first(where: { $0.id == upperIDs[0] }),
                   simd_length(phys(existing, config.aspect) - upperStart) < config.pinchDistance * 0.65 {
                    upperIDs = upper.map(\.id)
                    thumbStart = phys(thumb, config.aspect)
                    upperStart = physCenter(upper, config.aspect)
                    let diff = upperStart - thumbStart
                    startDist = simd_length(diff)
                    guard startDist > 0.05 else {
                        reset()
                        return (nil, false)
                    }
                    radial = diff / startDist
                    perp = SIMD2(-radial.y, radial.x)
                    moveStartTime = nil
                    return (nil, true)
                }
            }

            let trackedUpper = upperIDs.compactMap { id in down.first(where: { $0.id == id }) }
            guard trackedUpper.count == upperIDs.count, down.count == upperIDs.count + 1 else {
                reset()
                return (nil, false)
            }

            let curThumb = phys(thumb, config.aspect)
            let curUpper = physCenter(trackedUpper, config.aspect)
            let dThumb = curThumb - thumbStart
            let dUpper = curUpper - upperStart
            let thumbMove = simd_length(dThumb)
            let upperMove = simd_length(dUpper)

            // Таймаут считаем от начала реального движения верхних пальцев — неподвижно держать пальцы можно сколько угодно.
            if moveStartTime == nil && upperMove >= motionStartThreshold {
                moveStartTime = timestamp
            }
            if let started = moveStartTime {
                if timestamp < started {
                    moveStartTime = timestamp
                } else if timestamp - started > maxDuration {
                    phase = .rejected
                    if debug { ThumbBarLog.shared.log("TPINCH", "cancel timeout") }
                    return (nil, false)
                }
            }

            // Параллельное движение большого и верхнего(их) пальцев в одну сторону — скролл или Mission Control.
            if thumbMove > 0.025 && upperMove > 0.025 {
                let cosSim = simd_dot(dThumb / thumbMove, dUpper / upperMove)
                if cosSim > 0.5 {
                    phase = .rejected
                    if debug { ThumbBarLog.shared.log("TPINCH", String(format: "cancel parallel cos=%.2f", cosSim)) }
                    return (nil, false)
                }
            }

            if thumbMove > maxThumbMove {
                phase = .rejected
                if debug { ThumbBarLog.shared.log("TPINCH", String(format: "cancel thumbMove=%.3f", thumbMove)) }
                return (nil, false)
            }

            let dx = dUpper.x
            let dy = dUpper.y
            let curDist = simd_length(curUpper - curThumb)
            let radialDelta = curDist - startDist
            let tangentDelta = abs(simd_dot(dUpper, perp))

            // Ветка 2 верхних пальцев: разведение вверх от большого → Paste с новой строки (Shift+Enter + Cmd+V).
            if upperIDs.count == 2 {
                if radialDelta >= config.pinchDistance,
                   dy > 0,
                   dy >= abs(dx) * 0.65,
                   radialDelta > tangentDelta * 1.25,
                   timestamp - lastFireTime >= cooldown {
                    phase = .fired
                    lastFireTime = timestamp
                    let dur = moveStartTime.map { timestamp - $0 } ?? 0
                    ThumbBarLog.shared.log("TPINCH", String(format: "FIRE pasteNewLine dDist=%.3f dx=%.3f dy=%.3f tang=%.3f dur=%.3f",
                                                           radialDelta, dx, dy, tangentDelta, dur))
                    return (.copyPaste(.pasteNewLine), true)
                }
                // Если два верхних пальца явно пошли вбок или вниз — отпускаем.
                if (abs(dx) > 0.045 && abs(dx) > abs(dy) * 1.4) || (radialDelta < -0.045) {
                    phase = .rejected
                    if debug { ThumbBarLog.shared.log("TPINCH", String(format: "cancel 2f dir dDist=%.3f dx=%.3f dy=%.3f", radialDelta, dx, dy)) }
                    return (nil, false)
                }
                return (nil, true)
            }

            // 1. Горизонтальный свайп указательным ⬅️➡️ → переключение вкладок.
            if abs(dx) > abs(dy) * 1.5 {
                if tabsEnabled {
                    if abs(dx) >= config.tabSwipeDistance, timestamp - lastFireTime >= cooldown {
                        phase = .fired
                        lastFireTime = timestamp
                        let dur = moveStartTime.map { timestamp - $0 } ?? 0
                        let dir: TabDirection = dx > 0 ? .next : .prev
                        ThumbBarLog.shared.log("TABS", String(format: "FIRE %@ dx=%.3f dy=%.3f tMove=%.3f dur=%.3f",
                                                             dir.rawValue, dx, dy, thumbMove, dur))
                        return (.tab(dir), true)
                    }
                } else if abs(dx) > 0.035 {
                    phase = .rejected
                    if debug { ThumbBarLog.shared.log("TPINCH", String(format: "cancel sideways dx=%.3f dy=%.3f", dx, dy)) }
                    return (nil, false)
                }
            }

            // 2. Радиальное сведение/разведение (с выраженной вертикальной составляющей) → Copy / Paste.
            if pinchEnabled {
                if abs(radialDelta) >= config.pinchDistance,
                   abs(dy) >= abs(dx) * 0.65,
                   abs(radialDelta) > tangentDelta * 1.25,
                   timestamp - lastFireTime >= cooldown {
                    phase = .fired
                    lastFireTime = timestamp
                    let dur = moveStartTime.map { timestamp - $0 } ?? 0
                    let action: ForceClickAction = radialDelta < 0 ? .copy : .paste
                    ThumbBarLog.shared.log("TPINCH", String(format: "FIRE %@ dDist=%.3f dx=%.3f dy=%.3f tang=%.3f dur=%.3f",
                                                           action.rawValue, radialDelta, dx, dy, tangentDelta, dur))
                    return (.copyPaste(action), true)
                }
            } else if abs(dy) > 0.04 && abs(dy) > abs(dx) * 1.3 {
                // Вкладки включены, а Сведение выключено/исключено — вертикальное движение отпускаем.
                phase = .rejected
                if debug { ThumbBarLog.shared.log("TABS", String(format: "cancel vertical dy=%.3f dx=%.3f", dy, dx)) }
                return (nil, false)
            }

            return (nil, true)

        case .fired:
            // Обрабатывается до проверки числа пальцев выше.
            return (nil, true)

        case .rejected:
            return (nil, false)
        }
    }

    private mutating func reset() {
        phase = .idle
        thumbID = nil
        upperIDs.removeAll(keepingCapacity: true)
        moveStartTime = nil
    }

    mutating func cancelForClick() {
        if phase == .tracking {
            phase = .rejected
        }
    }
}

/// Один дожим на физический клик. Базу фиксируем в момент mouseDown.
/// Используется в режиме copyPasteMode == .forcePress (откат на предыдущий вариант).
struct ForcePressRecognizer {
    private var latest: [TouchPoint] = []
    private var latestTime = 0.0
    private var source: UInt = 0
    private var starts: [Int32: SIMD2<Float>] = [:]
    private var baseline: Float = 0
    private var began = 0.0
    private var aboveSince: Double?
    private var lastLogTime = -Double.infinity
    private(set) var fired = false

    mutating func resetAll() {
        latest.removeAll(keepingCapacity: true)
        latestTime = 0.0
        source = 0
        starts.removeAll(keepingCapacity: true)
        baseline = 0
        began = 0.0
        aboveSince = nil
        lastLogTime = -Double.infinity
        fired = false
    }

    private func pressure(_ down: [TouchPoint]) -> Float {
        down.map(\.zTotal).sorted(by: >).prefix(2).reduce(0, +) / 2
    }

    mutating func begin(fingers: Int) {
        _ = end()
        guard (2...3).contains(fingers), latest.count == fingers else { return }
        baseline = pressure(latest)
        began = latestTime
        for t in latest { starts[t.id] = SIMD2(t.x, t.y) }
    }

    mutating func end() -> Bool {
        defer { fired = false }
        starts.removeAll(keepingCapacity: true)
        aboveSince = nil
        return fired
    }

    mutating func process(_ touches: [TouchPoint], timestamp: Double, device: UInt = 0,
                          config: GestureConfig, debug: Bool = false) -> ForceClickAction? {
        if !starts.isEmpty && device != source { return nil }
        source = device
        latestTime = timestamp
        if timestamp < lastLogTime { lastLogTime = -Double.infinity }
        let down = touches.filter { $0.stage == 3 || $0.stage == 4 }
        latest = down
        if debug && down.count >= 2 && timestamp - lastLogTime >= 0.05 {
            lastLogTime = timestamp
            logFrame("hold", down, config)
        }
        guard !starts.isEmpty, !fired else { return nil }
        guard config.forceClickEnabled && config.copyPasteAllowed, down.count == starts.count,
              timestamp >= began, timestamp - began <= 1.2, down.allSatisfy({ t in
                  guard let start = starts[t.id] else { return false }
                  return simd_length(SIMD2(t.x, t.y) - start) <= 0.035
              }) else {
            starts.removeAll()
            return nil
        }
        let rise = pressure(down) - baseline
        guard rise >= config.threshold(for: down.count) else {
            aboveSince = nil
            return nil
        }
        if aboveSince == nil { aboveSince = timestamp }
        guard timestamp - began >= 0.055, let since = aboveSince,
              timestamp - since >= 0.025 else { return nil }
        fired = true
        let action: ForceClickAction = down.count == 2 ? .copy : .paste
        if debug { logFrame("FIRE_\(action.rawValue)", down, config) }
        return action
    }

    private func logFrame(_ reason: String, _ down: [TouchPoint], _ config: GestureConfig) {
        let sortedZ = down.map(\.zTotal).sorted(by: >)
        let avgZ = sortedZ.reduce(0, +) / Float(down.count)
        let avgD = down.reduce(Float(0)) { $0 + $1.zDensity } / Float(down.count)
        let top2 = sortedZ.prefix(2).reduce(0, +) / Float(min(2, down.count))
        let fingers = down.map { t -> String in
            let moved: Float
            if let s = starts[t.id] {
                moved = simd_length(SIMD2(t.x, t.y) - s)
            } else {
                moved = 0
            }
            return String(format: "{id:%d st:%d xy:%.2f,%.2f z:%.2f d:%.2f maj:%.1f min:%.1f ang:%.1f mv:%.3f}",
                          t.id, t.stage, t.x, t.y, t.zTotal, t.zDensity, t.majorAxis, t.minorAxis, t.angle, moved)
        }.joined(separator: " ")
        ThumbBarLog.shared.log("MT", String(format: "%@ n=%d avgZ=%.2f top2=%.2f avgD=%.2f thr=%.3f | %@",
                                           reason, down.count, avgZ, top2, avgD, config.threshold(for: down.count), fingers))
    }
}

/// Принимает сырые кадры мультитача и раздаёт их распознавателям (по одному на устройство).
final class TouchPipeline {
    static let shared = TouchPipeline()

    var onSwipe: ((SwipeDirection) -> Void)?
    var onThumbScrub: ((ThumbScrubEvent) -> Void)?
    var onMode: ((SuppressMode) -> Void)?
    var onCursorMode: ((CursorSuppressMode) -> Void)?
    var onPinchSuppress: ((Bool) -> Void)?
    var onForcePress: ((ForceClickAction) -> Void)?
    var onThumbAnchor: ((ThumbAnchorAction) -> Void)?
    var onMiddleClick: (() -> Void)?
    /// Вызывается в потоке мультитача, только если включена отладка.
    var onDebugFrame: (([TouchPoint], String) -> Void)?

    private let debugEnabled = OSAllocatedUnfairLock(initialState: false)
    private let latestDown = OSAllocatedUnfairLock(initialState: [TouchPoint]())
    private let pinchCancelRequested = OSAllocatedUnfairLock(initialState: false)
    private let middleTapCancelRequested = OSAllocatedUnfairLock(initialState: false)
    private let pipelineLock = NSLock()
    private var edgeRecognizers: [UInt: EdgeSwipeRecognizer] = [:]
    private var thumbRecognizers: [UInt: ThumbEdgeSwipeRecognizer] = [:]
    private var pinchRecognizers: [UInt: ThumbPinchRecognizer] = [:]
    private var middleTapRecognizers: [UInt: ThreeFingerTapRecognizer] = [:]
    private var lastCursorMode: CursorSuppressMode = .off
    private var lastPinchSuppress = false
    private let force = OSAllocatedUnfairLock(initialState: ForcePressRecognizer())

    func beginPress(fingers: Int) { force.withLock { $0.begin(fingers: fingers) } }
    @discardableResult func endPress() -> Bool { force.withLock { $0.end() } }
    func cancelForDrag() -> Bool {
        force.withLock {
            if $0.fired { return false }
            _ = $0.end()
            return true
        }
    }

    func cancelPinchForClick() {
        pinchCancelRequested.withLock { $0 = true }
    }

    func cancelMiddleTapForClick() {
        middleTapCancelRequested.withLock { $0 = true }
    }

    /// Проверяет режим «Большой + клик» по текущим активным касаниям (потокобезопасно, из EventTap).
    func evaluateThumbClick() -> ForceClickAction? {
        let down = latestDown.withLock { $0 }
        let config = Settings.shared.gesture
        let action = ThumbClickEvaluator.evaluate(downTouches: down, config: config)
        if let action {
            let desc = down.map { String(format: "(%.2f,%.2f)", $0.x, $0.y) }.joined(separator: " ")
            ThumbBarLog.shared.log("TCLICK", "FIRE \(action.rawValue) n=\(down.count) pts=\(desc)")
        }
        return action
    }

    /// Проверяет 3-пальцевый физический клик для среднего клика (потокобезопасно, из EventTap).
    func evaluatePhysicalMiddleClick() -> Bool {
        let down = latestDown.withLock { $0 }
        let config = Settings.shared.gesture
        let matched = MiddleClickEvaluator.shouldHandlePhysicalClick(downTouches: down, config: config)
        if matched {
            ThumbBarLog.shared.log("MCLICK", "FIRE physical click n=3")
        }
        return matched
    }

    private(set) var deviceCount: Int32 = 0

    /// Сколько пальцев сейчас касается трекпада (потокобезопасно, для EventTap).
    var currentFingerCount: Int { latestDown.withLock { $0.count } }

    func setDebug(_ enabled: Bool) { debugEnabled.withLock { $0 = enabled } }

    @discardableResult
    func start() -> Int32 {
        deviceCount = MTBStart(touchCallback)
        return deviceCount
    }

    @discardableResult
    func restart() -> Int32 {
        MTBStop()
        pipelineLock.lock()
        let wasScrubbing = thumbRecognizers.values.contains { $0.phase == .scrubbing }
        edgeRecognizers.removeAll()
        thumbRecognizers.removeAll()
        pinchRecognizers.removeAll()
        middleTapRecognizers.removeAll()
        lastCursorMode = .off
        lastPinchSuppress = false
        pipelineLock.unlock()
        force.withLock { $0.resetAll() }
        latestDown.withLock { $0.removeAll() }
        if wasScrubbing { onThumbScrub?(.cancel) }
        onMode?(.off)
        onCursorMode?(.off)
        onPinchSuppress?(false)
        return start()
    }

    fileprivate func handle(_ touches: [TouchPoint], timestamp: Double, device: UInt) {
        let debug = debugEnabled.withLock { $0 }
        let config = Settings.shared.gesture

        let down = touches.filter { ($0.stage == 3 || $0.stage == 4) && !config.isPalm($0) }
        latestDown.withLock { $0 = down }

        var newCursorMode: CursorSuppressMode?
        var thumbScrub: ThumbScrubEvent?
        var newPinchSuppress: Bool?
        var anchorAction: ThumbAnchorAction?
        var middleFired = false
        var debugPhaseText: String?

        pipelineLock.lock()
        // 1. Переключение окон (либо 2 пальца у края, либо большой палец-скраббер у края).
        let edgeRecognizer: EdgeSwipeRecognizer
        if let r = edgeRecognizers[device] {
            edgeRecognizer = r
        } else {
            edgeRecognizer = EdgeSwipeRecognizer()
            edgeRecognizer.onSwipe = { [weak self] in self?.onSwipe?($0) }
            edgeRecognizer.onMode = { [weak self] in self?.onMode?($0) }
            edgeRecognizers[device] = edgeRecognizer
        }
        edgeRecognizer.process(touches, timestamp: timestamp, config: config)

        var thumbRecognizer = thumbRecognizers[device] ?? ThumbEdgeSwipeRecognizer()
        let thumbResult = thumbRecognizer.process(touches, timestamp: timestamp, config: config, debug: debug)
        thumbRecognizers[device] = thumbRecognizer

        if thumbResult.cursor != lastCursorMode {
            lastCursorMode = thumbResult.cursor
            newCursorMode = thumbResult.cursor
        }
        thumbScrub = thumbResult.event
        let isScrubbing = (thumbRecognizer.phase == .scrubbing)

        // 2. Якорные жесты (большой внизу + указательный выше): «Сведение» (Copy/Paste) и «Вкладки» (⬅️➡️).
        // Пока активен скраббер окон, якорный распознаватель не вмешивается.
        var pinchRecognizer = pinchRecognizers[device] ?? ThumbPinchRecognizer()
        let cancelPinch = pinchCancelRequested.withLock { val -> Bool in
            let was = val
            val = false
            return was
        }
        if cancelPinch { pinchRecognizer.cancelForClick() }
        let anchorResult = pinchRecognizer.process(isScrubbing ? [] : touches, timestamp: timestamp, config: config, debug: debug)
        pinchRecognizers[device] = pinchRecognizer

        if anchorResult.suppressPinch != lastPinchSuppress {
            lastPinchSuppress = anchorResult.suppressPinch
            newPinchSuppress = anchorResult.suppressPinch
        }
        anchorAction = anchorResult.action

        // 3. Средний клик (3-пальцевый быстрый тап).
        var middleTap = middleTapRecognizers[device] ?? ThreeFingerTapRecognizer()
        let cancelMid = middleTapCancelRequested.withLock { val -> Bool in
            let was = val
            val = false
            return was
        }
        if cancelMid { middleTap.cancelForPhysicalClick() }
        middleFired = middleTap.process((isScrubbing || pinchRecognizer.phase == .fired) ? [] : touches, timestamp: timestamp, config: config, debug: debug)
        middleTapRecognizers[device] = middleTap

        if debug {
            let winPhase = config.windowSwipeMode == .thumb
                ? "thumb:\(thumbRecognizer.phase.rawValue)"
                : "2f:\(edgeRecognizer.phase.rawValue)"
            let anchorPhase = (config.copyPasteMode == .thumbPinch || config.tabSwitchEnabled)
                ? " anchor:\(pinchRecognizer.phase.rawValue)" : ""
            debugPhaseText = winPhase + anchorPhase
        }
        pipelineLock.unlock()

        if let newCursorMode { onCursorMode?(newCursorMode) }
        if let thumbScrub { onThumbScrub?(thumbScrub) }
        if let newPinchSuppress { onPinchSuppress?(newPinchSuppress) }
        if let anchorAction { onThumbAnchor?(anchorAction) }
        if middleFired { onMiddleClick?() }

        // 4. Откат на Force Press.
        let forceAction = force.withLock {
            $0.process(touches, timestamp: timestamp, device: device, config: config, debug: debug)
        }
        if let forceAction {
            onForcePress?(forceAction)
        }

        if let debugPhaseText {
            onDebugFrame?(touches, debugPhaseText)
        }
    }
}

private let touchCallback: MTBTouchCallback = { touches, count, timestamp, _, device in
    var points: [TouchPoint] = []
    if let touches, count > 0 {
        points.reserveCapacity(Int(count))
        for i in 0..<Int(count) {
            let t = touches[i]
            points.append(TouchPoint(id: t.pathIndex,
                                     x: t.normalized.position.x,
                                     y: t.normalized.position.y,
                                     stage: t.stage,
                                     zTotal: t.zTotal,
                                     zDensity: t.zDensity,
                                     majorAxis: t.majorAxis,
                                     minorAxis: t.minorAxis,
                                     angle: t.angle))
        }
    }
    TouchPipeline.shared.handle(points, timestamp: timestamp, device: device)
}
