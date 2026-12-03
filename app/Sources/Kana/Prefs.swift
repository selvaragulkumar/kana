import AppKit
import Combine

/// App-wide switches, persisted in UserDefaults. The language pair and devices stay in
/// `@AppStorage` inside the panel (same defaults domain).
@MainActor
final class Prefs: ObservableObject {
    static let shared = Prefs()
    private let d = UserDefaults.standard

    /// Off by default: our windows are left out of screen shares and recordings.
    @Published var visibleInShare: Bool {
        didSet { d.set(visibleInShare, forKey: "visibleInShare"); WindowPrivacy.applyAll() }
    }
    @Published var saveTranscripts: Bool {
        didSet { d.set(saveTranscripts, forKey: "saveTranscripts") }
    }
    /// The panel is collapsed into the floating bar; kept across launches.
    @Published var minimized: Bool {
        didSet { d.set(minimized, forKey: "minimized") }
    }
    /// Translation engine: "gemini" (default, your own voice) or "openai" (gpt-realtime-translate).
    @Published var engineProvider: String {
        didSet { d.set(engineProvider, forKey: "engineProvider") }
    }
    var usesOpenAI: Bool { engineProvider == "openai" }
    /// The talk key (••• › Talk key). Default Right ⌥: hold to talk, tap to toggle.
    @Published var talkKey: TalkKey {
        didSet { d.set(talkKey.rawValue, forKey: "talkKey") }
    }
    /// While open but not live, run the engine with `--passthrough` so Meet hears the mic and
    /// you hear Meet, untranslated. On by default.
    @Published var passthroughWhenIdle: Bool {
        didSet { d.set(passthroughWhenIdle, forKey: "passthroughWhenIdle") }
    }
    /// UI language (••• › Language): System follows the first preferred language (Japanese or
    /// English); English or 日本語 override it. Applied live: views observing Prefs re-render.
    @Published var language: L10n.Choice {
        didSet { d.set(language.rawValue, forKey: "uiLanguage"); L10n.set(language) }
    }
    /// "meeting" (Online, the default: Meet or Zoom through BlackHole) or "room" (In person:
    /// one room microphone, the talk key decides where it goes). See
    /// docs/superpowers/specs/2026-11-19-room-mode.md. Not saved while `ephemeral` (renders).
    @Published var mode: String {
        didSet { if !Self.ephemeral { d.set(mode, forKey: "mode") } }
    }
    var isRoom: Bool { mode == "room" }
    /// Offscreen renders flip `mode` without touching the user's saved choice.
    static var ephemeral = false
    /// The In person devices, kept apart from the Online microphone and earphones ("mic", "spk").
    /// Empty = the default: the Mac's built-in microphone, the system output, the Mac's speakers.
    static let roomMicKey = "roomMic"
    static let roomEarphonesKey = "roomEarphones"
    static let roomSpeakerKey = "roomSpeaker"
    /// Paths from the engine's last `saved` event, kept across launches.
    @Published var lastTranscriptMD: String? {
        didSet { d.set(lastTranscriptMD, forKey: "lastTranscriptMD") }
    }

    private init() {
        visibleInShare = d.bool(forKey: "visibleInShare")
        saveTranscripts = d.object(forKey: "saveTranscripts") as? Bool ?? true
        lastTranscriptMD = d.string(forKey: "lastTranscriptMD")
        minimized = d.bool(forKey: "minimized")
        engineProvider = d.string(forKey: "engineProvider") == "openai" ? "openai" : "gemini"
        talkKey = d.string(forKey: "talkKey").flatMap(TalkKey.init(rawValue:)) ?? .rightOption
        passthroughWhenIdle = d.object(forKey: "passthroughWhenIdle") as? Bool ?? true
        mode = d.string(forKey: "mode") == "room" ? "room" : "meeting"
        language = d.string(forKey: "uiLanguage").flatMap(L10n.Choice.init(rawValue:)) ?? .system
        L10n.set(language)
    }
}

/// Applies the screen-share preference to our windows. `.none` keeps a window out of
/// screenshots, screen recordings and screen sharing; `.readOnly` is the normal behaviour.
@MainActor
enum WindowPrivacy {
    static func apply(_ window: NSWindow) {
        // The status-bar item lives in the system menu bar; leave that one alone.
        guard !String(describing: type(of: window)).contains("StatusBar") else { return }
        window.sharingType = Prefs.shared.visibleInShare ? .readOnly : .none
    }

    static func applyAll() {
        NSApp?.windows.forEach(apply)
    }

    /// Catches windows created later (the menu-bar panel is created lazily on first open).
    static func observe() {
        let nc = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { note in
                guard let w = note.object as? NSWindow else { return }
                MainActor.assumeIsolated {
                    let want: NSWindow.SharingType = Prefs.shared.visibleInShare ? .readOnly : .none
                    if w.sharingType != want { apply(w) }
                }
            }
        }
    }
}
