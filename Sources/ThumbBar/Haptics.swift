import AppKit
import Foundation
import MTBridge
import os

enum HapticStyle: String, CaseIterable, Sendable {
    case custom
    case system
    case off

    var title: String {
        switch self {
        case .custom: return L10n.t("Фирменный", "Custom")
        case .system: return L10n.t("Системный", "System")
        case .off: return L10n.t("Выкл", "Off")
        }
    }
}

/// Семантические тактильные сигналы для каждого жеста ThumbBar.
enum HapticCue: String, CaseIterable, Sendable {
    case scrubStep
    case windowCommit
    case scrubCancel
    case edge
    case copy
    case paste
    case tab
    case middleClick

    var title: String {
        switch self {
        case .scrubStep: return L10n.t("Шаг ленты", "Scrub Tick")
        case .windowCommit: return L10n.t("Окно", "Window")
        case .scrubCancel: return L10n.t("Отмена", "Cancel")
        case .edge: return L10n.t("Край", "Edge")
        case .copy: return L10n.t("Копировать", "Copy")
        case .paste: return L10n.t("Вставить", "Paste")
        case .tab: return L10n.t("Вкладка", "Tab")
        case .middleClick: return L10n.t("Средний", "Middle")
        }
    }
}

/// Управляет тактильным откликом трекпада (Taptic Engine):
/// - в режиме .custom воспроизводит фирменные микро-сигнатуры через MTActuatorActuate (с авто-fallback на систему);
/// - в режиме .system использует стандартный NSHapticFeedbackManager;
/// - в режиме .off полностью отключает отклик.
enum Haptics {
    private struct Pulse {
        let id: Int32
        let flags: UInt32
        /// Базовая сила импульса (умножается на hapticIntensity). При hapticIntensity == 0 передаём 0.0 (тихий заводской импульс).
        let intensity: Float
        /// Пауза ПОСЛЕ завершения предыдущего импульса (в миллисекундах).
        let gapAfterPrevMs: Int
    }

    private static let queue = DispatchQueue(label: "com.daniil.thumbbar.haptics", qos: .userInteractive)
    private static let state = OSAllocatedUnfairLock(initialState: (generation: UInt64(0), loggedFailure: false))

    static var isCustomHardwareAvailable: Bool {
        MTBHasActuator()
    }

    static func play(_ cue: HapticCue) {
        let cfg = Settings.shared.gesture
        guard cfg.hapticStyle != .off else { return }

        let gen = state.withLock { s -> UInt64 in
            s.generation &+= 1
            return s.generation
        }

        if cfg.hapticStyle == .system || !MTBHasActuator() {
            playSystemFallback(cue, generation: gen)
            return
        }

        let pulses = recipe(for: cue)
        let scale = cfg.hapticIntensity
        scheduleCustomStep(pulses: pulses, index: 0, cue: cue, scale: scale, generation: gen)
    }

    /// Цепочечный запуск: таймер паузы до следующего импульса стартует строго ПОСЛЕ фактического
    /// завершения предыдущего MTBActuate, поэтому импульсы никогда не догоняют друг друга и не слипаются.
    private static func scheduleCustomStep(pulses: [Pulse], index: Int, cue: HapticCue,
                                           scale: Float, generation: UInt64) {
        guard index < pulses.count else { return }
        let pulse = pulses[index]

        let run: () -> Void = {
            guard state.withLock({ $0.generation == generation }) else { return }
            let amp: Float
            if scale <= 0.01 {
                amp = 0.0
            } else {
                amp = min(2.0, max(0.15, pulse.intensity * scale))
            }
            let res = MTBActuate(pulse.id, pulse.flags, amp, 0.0)
            if res != 0 {
                let shouldLog = state.withLock { s -> Bool in
                    guard !s.loggedFailure else { return false }
                    s.loggedFailure = true
                    return true
                }
                if shouldLog {
                    ThumbBarLog.shared.log("HAPTIC", "MTActuate failed code=\(res) id=\(pulse.id) -> fallback system")
                }
                if index == 0 {
                    playSystemFallback(cue, generation: generation)
                }
                return
            }

            let nextIndex = index + 1
            if nextIndex < pulses.count {
                scheduleCustomStep(pulses: pulses, index: nextIndex, cue: cue, scale: scale, generation: generation)
            }
        }

        if pulse.gapAfterPrevMs <= 0 {
            queue.async(execute: run)
        } else {
            queue.asyncAfter(deadline: .now() + .milliseconds(pulse.gapAfterPrevMs), execute: run)
        }
    }

    /// Короткие обёртки для обратной совместимости.
    static func tick() { play(.tab) }
    static func edge() { play(.edge) }

    // MARK: - Рецепты тактильных сигнатур

    private static func recipe(for cue: HapticCue) -> [Pulse] {
        switch cue {
        case .scrubStep:
            // Деликатный сухой тик на каждое окно в скраббере (~чуть мягче фиксации).
            return [Pulse(id: 4, flags: 0, intensity: 0.72, gapAfterPrevMs: 0)]

        case .windowCommit:
            // Уверенный «приземляющий» щелчок (~+20% к системному клику).
            return [Pulse(id: 5, flags: 0, intensity: 0.88, gapAfterPrevMs: 0)]

        case .scrubCancel:
            // Спокойный мягкий возврат, если отпустил на исходном окне.
            return [Pulse(id: 3, flags: 0, intensity: 0.75, gapAfterPrevMs: 0)]

        case .edge:
            // Аккуратный двойной глухой упор «дальше окон нет».
            return [
                Pulse(id: 3, flags: 0, intensity: 0.80, gapAfterPrevMs: 0),
                Pulse(id: 3, flags: 0, intensity: 0.62, gapAfterPrevMs: 52),
            ]

        case .copy:
            // «Схватил»: аккуратный восходящий двойной щелчок с чёткой паузой 68 мс.
            return [
                Pulse(id: 4, flags: 0, intensity: 0.65, gapAfterPrevMs: 0),
                Pulse(id: 5, flags: 0, intensity: 0.86, gapAfterPrevMs: 68),
            ]

        case .paste:
            // «Выложил»: идеально симметричный нисходящий двойной щелчок к Copy (74 мс).
            return [
                Pulse(id: 5, flags: 0, intensity: 0.86, gapAfterPrevMs: 0),
                Pulse(id: 4, flags: 0, intensity: 0.65, gapAfterPrevMs: 74),
            ]

        case .tab:
            // Сухой чёткий щелчок перелистывания вкладки (~+20% к системному).
            return [Pulse(id: 4, flags: 0, intensity: 0.88, gapAfterPrevMs: 0)]

        case .middleClick:
            // Уверенный одиночный клик средней кнопки (ровно с остальными на тапе и клике).
            return [Pulse(id: 5, flags: 0, intensity: 0.95, gapAfterPrevMs: 0)]
        }
    }

    // MARK: - Системный fallback (NSHapticFeedbackManager)

    private static func playSystemFallback(_ cue: HapticCue, generation: UInt64) {
        let steps: [(NSHapticFeedbackManager.FeedbackPattern, Int)]
        switch cue {
        case .scrubStep, .tab:
            steps = [(.alignment, 0)]
        case .windowCommit, .middleClick:
            steps = [(.generic, 0)]
        case .scrubCancel:
            return
        case .edge:
            steps = [(.levelChange, 0)]
        case .copy:
            steps = [(.alignment, 0), (.generic, 68)]
        case .paste:
            steps = [(.generic, 0), (.alignment, 74)]
        }

        func runStep(_ idx: Int) {
            guard idx < steps.count else { return }
            let (pattern, gap) = steps[idx]
            let fire: () -> Void = {
                guard state.withLock({ $0.generation == generation }) else { return }
                NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
                if idx + 1 < steps.count {
                    runStep(idx + 1)
                }
            }
            if gap <= 0 {
                DispatchQueue.main.async(execute: fire)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(gap), execute: fire)
            }
        }

        runStep(0)
    }
}
