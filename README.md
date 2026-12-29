<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="ThumbBar App Icon" />
</p>

<h1 align="center">ThumbBar</h1>

<p align="center">
  <strong>Turn the bottom edge of your MacBook trackpad into an iPhone-style home bar — plus natural one-handed gestures for copy/paste, tabs, and middle-click.</strong>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14%2B-0A84FF?style=flat-square" alt="macOS 14+" />
  <img src="https://img.shields.io/badge/Arch-Apple%20Silicon%20%2B%20Intel-34C759?style=flat-square" alt="Universal Binary" />
  <img src="https://img.shields.io/badge/Written%20in-Swift-F05138?style=flat-square" alt="Swift" />
  <img src="https://img.shields.io/badge/License-MIT-8E8E93?style=flat-square" alt="MIT License" />
</p>

---

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/demos/window-scrubber.gif" width="320" alt="Window Switching and Live Scrubber gesture" /><br />
      <strong>Window Switching &amp; Live Scrubber</strong><br />
      <sub>Slide your thumb along the bottom lid-notch edge to flick back or scrub open windows.</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/demos/copy-paste.gif" width="320" alt="Copy and Paste gesture" /><br />
      <strong>Copy &amp; Paste</strong><br />
      <sub>Rest your thumb at the bottom edge, then curl in to Copy (<code>⌘C</code>) or extend out to Paste (<code>⌘V</code>).</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/demos/tab-switch.gif" width="320" alt="Tab Switching gesture" /><br />
      <strong>Tab Switching</strong><br />
      <sub>Rest your thumb at the bottom edge, then swipe left or right with your index finger.</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/demos/middle-click.gif" width="320" alt="Middle Click gesture" /><br />
      <strong>Middle Click</strong><br />
      <sub>Light 3-finger tap to open links in a background tab or close tabs.</sub>
    </td>
  </tr>
</table>

## Why ThumbBar?

Using a MacBook one-handed on the trackpad makes one gap stand out immediately: there is no fast, iOS-style way to swipe back to your previous window without opening Mission Control or reaching for `⌘Tab`.

ThumbBar is built around the **natural resting posture** of a single hand on a MacBook trackpad: your **thumb** already sits along the bottom lid-opening notch while your **index finger** rests above it in the center.

Around that single posture, ThumbBar adds **4 focused gestures** — window switching & live scrubbing, copy/paste, tab switching, and middle-click — designed to stay out of the way of native 2-finger scrolling, 3-finger Spaces/Mission Control, and text selection.

---

## The 4 Gestures

| Gesture | How to perform it | What it does |
|---|---|---|
| **Window Switching & Live Scrubber** | Slide your **thumb** along the bottom lid-notch edge | **Quick flick:** instant iOS-style switch to the previous window.<br>**Hold & slide:** scrub live through open windows in a Liquid Glass strip and release directly on the window you want — without flashing apps in between. |
| **Copy & Paste** | Rest your **thumb** at the bottom edge, then **curl in** or **extend out** with your index finger *(or 2 fingers up)* | **Curl in:** Copy (`⌘C`) · **Extend 1 finger up:** Paste (`⌘V`) · **Extend 2 fingers up:** Paste on a new line (`⇧↩` + `⌘V`).<br>Cursor stays completely still during the gesture. Works with both text and files in Finder. |
| **Tab Switching** | Rest your **thumb** at the bottom edge, then swipe **left / right** with your index finger | Switches tabs across Chrome, Safari, Arc, Brave, Firefox, Finder, VS Code, Terminal, and more. |
| **Middle Click** | Light **tap or click with 3 fingers** | Opens links in a background tab or closes tabs. |

> **Tip:** ThumbBar tracks history **per window**, not just per app — so switching back and forth between two browser windows works just like switching between different apps.

---

## Designed to Feel Like macOS

- **Native Liquid Glass HUD:** Uses AppKit's `NSGlassEffectView` on macOS 26+ (with `NSVisualEffectView` fallback on macOS 14–15) and 120 Hz interruptible `CASpringAnimation` physics tailored to each gesture.
- **Custom Taptic Engine Haptics:** Distinct, subtle haptic signatures powered by the MacBook's Force Touch actuator (`MTActuatorActuate`) with automatic fallback to `NSHapticFeedbackManager` and adjustable strength.
- **Easy Mode & Pro Mode:** Clean, zero-jargon **Easy Mode** by default (4 gesture toggles, haptic level, ignored apps, Launch at Login, language); switch to **Pro Mode** anytime for live touch visualization, zone calibration, alternative Copy/Paste modes (*Pinch*, *Thumb + Click*, *Force Press*), per-gesture app exclusions, and diagnostics.
- **Per-App Exclusions:** Pause all gestures (or individual ones) in specific apps directly from the menu bar or settings.
- **Bilingual (EN / RU):** Follows your macOS language automatically, with instant live switching in Settings.
- **Lightweight & Native:** Pure Swift + a tiny C bridge. ~2.6 MB download, no Electron, minimal idle footprint.

---

## Privacy & Permissions

ThumbBar is **100% local and offline**:

- Zero network requests, zero telemetry, zero analytics, zero auto-updaters phoning home.
- Never reads clipboard contents or logs keystrokes.
- Minimal local startup/error logs live in `~/Library/Logs/ThumbBar/thumbbar.log` (verbose gesture logging is **off** by default).

### Why Accessibility Permission Is Required

ThumbBar requests macOS **Accessibility** permission for three specific tasks (all visible in [`Sources/ThumbBar/EventTap.swift`](Sources/ThumbBar/EventTap.swift) and [`Sources/ThumbBar/Windows.swift`](Sources/ThumbBar/Windows.swift)):

1. **Per-window switching:** Observing active window focus changes and raising the target window when you flick or scrub.
2. **Preventing accidental zoom & cursor drift:** Running a `CGEventTap` that stays attached while ThumbBar is enabled and passes all events through untouched, suppressing scroll/pinch/cursor movement **only** during an active thumb-anchored gesture.
3. **Triggering actions:** Posting standard `⌘C`, `⌘V`, tab-switch, and middle-click system events when a gesture completes.

---

## Installation

### Option 1 — Download `.dmg` (Recommended)

1. Download **`ThumbBar-1.0.1-universal.dmg`** from [Releases](https://github.com/Matrixdan4444/ThumbBar/releases/latest) (SHA-256 checksum is published on the release page).
2. Drag **ThumbBar** into `/Applications`.
3. Because ThumbBar is a free, open-source project without a paid Apple Developer notarization certificate, macOS Gatekeeper will warn you on first launch:
   - Try opening **ThumbBar** once (click **Done** on the Gatekeeper dialog).
   - Open **System Settings → Privacy & Security**, scroll to the **Security** section, and click **Open Anyway**.
   - *(Optional terminal alternative: `xattr -cr /Applications/ThumbBar.app` clears the quarantine attribute directly.)*
4. Launch **ThumbBar** and grant **Accessibility** access when prompted — everything activates automatically as soon as you flip the switch.

> **Updating to a newer version:** Because release builds are ad-hoc signed, macOS may keep an outdated Accessibility entry for the previous version even if the toggle still looks enabled. Click **Reset Entry** in ThumbBar's permission banner (or remove the old `ThumbBar` entry with the `−` button in **System Settings → Privacy & Security → Accessibility** and add it again).

### Option 2 — Build from Source

Requires macOS 14+ and Xcode Command Line Tools (`xcode-select --install`).

```zsh
git clone https://github.com/Matrixdan4444/ThumbBar.git
cd ThumbBar

# Optional: create a local self-signed dev certificate so macOS preserves
# your Accessibility permission across local rebuilds:
./scripts/setup-signing.sh

./scripts/build-app.sh
open build/ThumbBar.app
```

To package a Universal Binary `.dmg` locally:

```zsh
./scripts/release-dmg.sh
```

---

## Compatibility

- **macOS 14.0 (Sonoma)** or newer (native Liquid Glass HUD on macOS 26+).
- **Universal Binary:** Built for both **Apple Silicon (`arm64`)** and **Intel (`x86_64`)**.
  - *Tested daily on Apple Silicon (MacBook Pro 16" M1 Max).*
  - *Intel Macs with a Force Touch trackpad on macOS 14+ are supported — feedback and issue reports are very welcome!*
- Requires a built-in MacBook Force Touch trackpad or external Apple Magic Trackpad.

---

## Architecture

| Path | Responsibility |
|---|---|
| `Sources/MTBridge` | Minimal C bridge over `MultitouchSupport.framework` (`dlopen` raw touch frames & `MTActuatorActuate`) |
| `Sources/ThumbBar/AppDelegate.swift` | Menu bar status item, single-instance guard, onboarding & Accessibility lifecycle |
| `Sources/ThumbBar/Gesture.swift` | State machines for thumb window scrubber, thumb-anchor copy/paste & tabs, 3-finger tap, palm rejection |
| `Sources/ThumbBar/EventTap.swift` | `CGEventTap` cursor/scroll/pinch suppression during gestures and synthetic event dispatch |
| `Sources/ThumbBar/Windows.swift` | Per-window MRU history via Accessibility notifications & focused window raising |
| `Sources/ThumbBar/Navigator.swift` | Live window scrubbing & iOS-style window switch session management |
| `Sources/ThumbBar/HUD.swift` | Native `NSGlassEffectView` HUD & 120 Hz spring animations |
| `Sources/ThumbBar/Haptics.swift` | Chained Taptic Engine signatures with system fallback |
| `Sources/ThumbBar/Settings.swift` | Persistent user preferences, Easy/Pro presets & per-app exclusion lists |
| `Sources/ThumbBar/DebugView.swift` | Easy Mode & Pro Mode SwiftUI settings and live touch monitor |
| `Sources/ThumbBar/Localization.swift` | Instant live EN + RU localization |
| `Sources/ThumbBar/LaunchAtLogin.swift` | Native `SMAppService.mainApp` Login Item integration |

---

## License

Released under the [MIT License](LICENSE).
