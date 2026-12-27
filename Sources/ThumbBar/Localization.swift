import Foundation
import os

enum AppLanguage: String, CaseIterable, Sendable {
    case system
    case en
    case ru

    var title: String {
        switch self {
        case .system: return L10n.t("Системный", "System")
        case .en: return "English"
        case .ru: return "Русский"
        }
    }
}

/// Потокобезопасная локализация EN + RU без зависимости от SwiftPM resource bundles.
/// По умолчанию выбирает язык по системной локали macOS (ru* → русский, иначе английский),
/// а при смене языка в настройках сразу обновляет UI, меню и HUD без перезапуска.
enum L10n {
    private static let lock = OSAllocatedUnfairLock(initialState: AppLanguage.system)

    static func setLanguage(_ language: AppLanguage) {
        lock.withLock { $0 = language }
    }

    static var currentLanguage: AppLanguage {
        lock.withLock { $0 }
    }

    static var isRussian: Bool {
        switch currentLanguage {
        case .ru:
            return true
        case .en:
            return false
        case .system:
            return Locale.preferredLanguages.first?.lowercased().hasPrefix("ru") ?? false
        }
    }

    static func t(_ ru: String, _ en: String) -> String {
        isRussian ? ru : en
    }

    static func stayIn(_ appName: String) -> String {
        isRussian ? "Остаться в \(appName)" : "Stay in \(appName)"
    }

    static func excludeIn(_ appName: String) -> String {
        isRussian ? "Исключить в «\(appName)»" : "Ignore in “\(appName)”"
    }

    static func enableIn(_ appName: String) -> String {
        isRussian ? "Включить в «\(appName)»" : "Enable in “\(appName)”"
    }

    static func disableIn(_ appName: String) -> String {
        isRussian ? "Отключить в «\(appName)»" : "Disable in “\(appName)”"
    }

    static func trackpadConnected(_ count: Int32) -> String {
        isRussian ? "подключён (\(count))" : "connected (\(count))"
    }

    static func noExclusions(for gestureTitle: String) -> String {
        isRussian
            ? "Для жеста «\(gestureTitle)» исключений нет. Текущее приложение также можно добавить из меню наверху экрана."
            : "No ignored apps for “\(gestureTitle)”. You can also pause the active app from the menu bar."
    }

    static func launchAtLoginError(_ detail: String) -> String {
        isRussian ? "Не удалось изменить автозапуск: \(detail)" : "Couldn't update Launch at Login: \(detail)"
    }

    static func verboseLogHint(_ path: String) -> String {
        isRussian
            ? "По умолчанию записываются только запуск и ошибки. Включите, чтобы записывать каждый жест в \(path)."
            : "Only startup and errors are logged by default. Enable to record every gesture in \(path)."
    }
}
