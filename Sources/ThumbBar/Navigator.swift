import AppKit

/// Серия переключений «как в iOS» + визуальный скраббер большим пальцем:
/// - в скраббере палец скользит по ленте окон без переключения фокуса, а на отрыве прыгает сразу на выбранное окно;
/// - после отрыва порядок окон заморожен ещё на commitDelay, чтобы можно было дошагнуть назад/вперёд;
/// - после паузы (или клика/клавиши) выбранное окно поднимается на вершину истории.
final class Navigator {
    private let tracker: WindowTracker
    private var snapshot: [TrackedWindow] = []
    private var index = 0
    private var active = false
    private var scrubbing = false
    private var scrubBaseIndex = 0
    private var scrubPreviewIndex = 0
    private var scrubStartedSeries = false
    private var commitWork: DispatchWorkItem?

    var isActive: Bool { active }
    var isScrubbing: Bool { scrubbing }

    init(tracker: WindowTracker) {
        self.tracker = tracker
    }

    // MARK: - Интерактивный скраббер (большой палец)

    func updateScrub(_ rawStep: Int, reversed: Bool) {
        let delta = reversed ? -rawStep : rawStep

        if !scrubbing {
            commitWork?.cancel()
            commitWork = nil
            if !active {
                tracker.refreshFrontmost()
                snapshot = tracker.stack.filter(\.isUsable)
                index = 0
                guard snapshot.count > 1 else {
                    Haptics.edge()
                    HUD.shared.showMessage(L10n.t("Нет предыдущего окна", "No previous window"))
                    return
                }
                active = true
                tracker.suspended = true
                scrubStartedSeries = true
            } else {
                scrubStartedSeries = false
            }
            scrubBaseIndex = index
            scrubPreviewIndex = index
            scrubbing = true
        }

        let desired = scrubBaseIndex + delta
        let clamped = max(0, min(snapshot.count - 1, desired))
        let hitEdge = desired < 0 || desired >= snapshot.count
        var edgeBump = 0

        if clamped != scrubPreviewIndex {
            scrubPreviewIndex = clamped
            Haptics.play(.scrubStep)
        } else if hitEdge {
            Haptics.play(.edge)
            // Знак визуального отбоя на экране совпадает с тем, в какой край ленты упёрлись.
            edgeBump = desired < 0 ? (reversed ? 1 : -1) : (reversed ? -1 : 1)
        }

        HUD.shared.showScrubber(windows: snapshot,
                                selectedIndex: scrubPreviewIndex,
                                originIndex: scrubBaseIndex,
                                reversed: reversed,
                                isScrubbing: true,
                                edgeBump: edgeBump)
    }

    func commitScrub(_ rawStep: Int, reversed: Bool) {
        guard scrubbing else { return }
        let delta = reversed ? -rawStep : rawStep
        let target = max(0, min(snapshot.count - 1, scrubBaseIndex + delta))
        scrubbing = false

        // Вернулись на исходное окно (или упёрлись в 0) — отмена без смены фокуса.
        if target == scrubBaseIndex {
            Haptics.play(.scrubCancel)
            HUD.shared.hide()
            if scrubStartedSeries {
                active = false
                tracker.suspended = false
                snapshot = []
                index = 0
            } else {
                scheduleCommit()
            }
            return
        }

        let dir = target > scrubBaseIndex ? 1 : -1
        var cursor = target
        while cursor >= 0 && cursor < snapshot.count {
            let window = snapshot[cursor]
            if WindowFocuser.focus(window) {
                index = cursor
                Haptics.play(.windowCommit)
                HUD.shared.showScrubber(windows: snapshot,
                                        selectedIndex: index,
                                        originIndex: index,
                                        reversed: reversed,
                                        isScrubbing: false)
                scheduleCommit()
                return
            }
            // Окно исчезло за время скраббера — выкидываем и пробуем ближайшее живое.
            tracker.remove(window)
            snapshot.remove(at: cursor)
            if dir < 0 { cursor -= 1 }
        }

        Haptics.edge()
        HUD.shared.hide()
        scheduleCommit()
    }

    func cancelScrub() {
        guard scrubbing else { return }
        scrubbing = false
        HUD.shared.hide()
        if scrubStartedSeries {
            active = false
            tracker.suspended = false
            snapshot = []
            index = 0
        } else {
            scheduleCommit()
        }
    }

    // MARK: - Пошаговый свайп (2-пальцевый режим)

    /// delta = +1 — назад по истории (предыдущее окно), -1 — вперёд.
    func step(_ delta: Int, reversed: Bool = false) {
        if !active {
            tracker.refreshFrontmost()
            snapshot = tracker.stack.filter(\.isUsable)
            index = 0
            guard snapshot.count > 1 else {
                Haptics.edge()
                HUD.shared.showMessage(L10n.t("Нет предыдущего окна", "No previous window"))
                return
            }
            active = true
            tracker.suspended = true
        }

        var target = index + delta
        while target >= 0 && target < snapshot.count {
            let window = snapshot[target]
            if WindowFocuser.focus(window) {
                index = target
                Haptics.play(.windowCommit)
                HUD.shared.showScrubber(windows: snapshot,
                                        selectedIndex: index,
                                        originIndex: index,
                                        reversed: reversed,
                                        isScrubbing: false)
                scheduleCommit()
                return
            }
            // Окно исчезло — выкидываем и пробуем следующее в том же направлении.
            tracker.remove(window)
            snapshot.remove(at: target)
            if delta < 0 { target -= 1 }
        }
        // Упёрлись в конец истории.
        Haptics.edge()
        scheduleCommit()
    }

    func commit() {
        commitWork?.cancel()
        commitWork = nil
        guard active, !scrubbing else { return }
        active = false
        tracker.suspended = false
        if index < snapshot.count {
            tracker.moveToTop(snapshot[index])
        }
        snapshot = []
        index = 0
    }

    private func scheduleCommit() {
        commitWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.commit() }
        commitWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Settings.shared.commitDelay, execute: work)
    }
}
