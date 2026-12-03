import AppKit
import Foundation

/// Names that identify the app on disk and in the environment, in one place.
enum AppID {
    /// Folder under ~/Library/Application Support.
    static let supportFolder = "kana"
    /// Override command for the engine (testing hook).
    static let engineCommandEnv = ["KANA_ENGINE_CMD"]
    /// The engine package, launched with `python -m`.
    static let engineModule = "kana"
}

/// Where the engine lives and how to launch it. Lookup order:
/// 1. a checkout chosen in Setup (`~/Library/Application Support/<app>/engine_path`), when the
///    user picked it over the bundled engine (defaults key `engineUseCheckout`) or when the app
///    has no bundled engine (built from source with `build.sh --install`),
/// 2. the bundled engine, `Contents/Resources/engine/python/bin/python3` (DMG builds),
/// 3. the repo the running binary was built in (`<repo>/app/build/…` or `<repo>/app/.build/…`),
/// 4. none: Setup shows "Engine not found" with a folder picker.
enum EngineLocation {
    /// A resolved engine: the interpreter that runs `-m kana`, and the folder it runs in.
    struct Resolved: Equatable {
        let python: URL
        let root: URL
        let bundled: Bool
    }

    static let useCheckoutKey = "engineUseCheckout"

    static var supportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent(AppID.supportFolder, isDirectory: true)
    }

    static var engineFile: URL { supportDir.appendingPathComponent("engine_path") }

    /// `Contents/Resources/engine` when this app carries its own Python runtime.
    static var bundledRoot: URL? {
        guard let dir = Bundle.main.resourceURL?.appendingPathComponent("engine", isDirectory: true),
              FileManager.default.isExecutableFile(atPath: bundledPython(dir).path) else { return nil }
        return dir
    }

    private static func bundledPython(_ dir: URL) -> URL { dir.appendingPathComponent("python/bin/python3") }

    /// Python version of the bundled engine, from its VERSION file ("3.13.18 20261110 arm64").
    static var bundledVersion: String? {
        guard let dir = bundledRoot,
              let raw = try? String(contentsOf: dir.appendingPathComponent("VERSION"), encoding: .utf8) else { return nil }
        return raw.split(separator: " ").first.map(String.init)
    }

    /// The checkout recorded in engine_path, if any.
    static var checkoutRoot: URL? {
        guard let raw = try? String(contentsOf: engineFile, encoding: .utf8) else { return nil }
        let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return nil }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
    }

    /// The user picked a checkout over the bundled engine (Setup › Engine).
    static var prefersCheckout: Bool {
        get { UserDefaults.standard.bool(forKey: useCheckoutKey) }
        set { UserDefaults.standard.set(newValue, forKey: useCheckoutKey) }
    }

    static var resolved: Resolved? {
        let bundled = bundledRoot
        if let checkout = checkoutRoot, prefersCheckout || bundled == nil {
            return Resolved(python: checkout.appendingPathComponent(".venv/bin/python"), root: checkout, bundled: false)
        }
        if let bundled {
            // The bundle is read-only and signed: the engine runs in the support folder.
            return Resolved(python: bundledPython(bundled), root: supportDir, bundled: true)
        }
        let exe = Bundle.main.executableURL?.resolvingSymlinksInPath().path ?? ""
        for marker in ["/app/build/", "/app/.build/"] {
            if let r = exe.range(of: marker) {
                let repo = URL(fileURLWithPath: String(exe[..<r.lowerBound]), isDirectory: true)
                return Resolved(python: repo.appendingPathComponent(".venv/bin/python"), root: repo, bundled: false)
            }
        }
        return nil
    }

    /// The engine folder: a checkout, or the support folder for the bundled engine. `.env` lives here.
    static var root: URL? { resolved?.root }

    /// An engine can be launched.
    static var found: Bool {
        if overrideCommand != nil { return true }
        guard let r = resolved else { return false }
        return r.bundled || usable(r.root)
    }

    /// Validates a chosen folder (has `.venv/bin/python` and an engine package), records it and
    /// uses it from now on, also over a bundled engine.
    static func choose(_ folder: URL) throws {
        guard usable(folder) else { throw EngineError.notAnEngine(folder.path) }
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        try (folder.path + "\n").write(to: engineFile, atomically: true, encoding: .utf8)
        prefersCheckout = true
    }

    static func usable(_ folder: URL) -> Bool {
        FileManager.default.isExecutableFile(atPath: folder.appendingPathComponent(".venv/bin/python").path)
            && isDirectory(folder.appendingPathComponent(AppID.engineModule))
    }


    private static func isDirectory(_ url: URL) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &d) && d.boolValue
    }

    /// Override command, e.g. `python3 /path/to/fake_engine.py`. Testing hook.
    static var overrideCommand: String? {
        let env = ProcessInfo.processInfo.environment
        for name in AppID.engineCommandEnv {
            if let cmd = env[name]?.trimmingCharacters(in: .whitespacesAndNewlines), !cmd.isEmpty { return cmd }
        }
        return nil
    }

    /// Builds a Process for the engine with the given extra arguments. Throws a readable error
    /// when no engine is found.
    static func makeProcess(arguments: [String], extraEnv: [String: String] = [:]) throws -> Process {
        let p = Process()
        let resolved = self.resolved
        var env = ProcessInfo.processInfo.environment
        if let cmd = overrideCommand {
            // `sh -c '<cmd> "$@"' name args...` keeps the override's own quoting and appends ours.
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", "exec \(cmd) \"$@\"", "engine"] + arguments
        } else {
            guard let resolved else { throw EngineError.notFound }
            guard FileManager.default.isExecutableFile(atPath: resolved.python.path) else {
                throw EngineError.missingPython(resolved.python.path)
            }
            p.executableURL = resolved.python
            p.arguments = ["-m", AppID.engineModule] + arguments
            if resolved.bundled {
                // Self-contained: nothing from the user's own Python setup leaks in, and no
                // bytecode is written into the signed bundle (it ships precompiled).
                for name in ["PYTHONPATH", "PYTHONHOME", "PYTHONSTARTUP", "PYTHONUSERBASE", "VIRTUAL_ENV"] {
                    env.removeValue(forKey: name)
                }
                env["PYTHONNOUSERSITE"] = "1"
                env["PYTHONDONTWRITEBYTECODE"] = "1"
                env["PYTHONSAFEPATH"] = "1"
                try? FileManager.default.createDirectory(at: resolved.root, withIntermediateDirectories: true)
            }
        }
        if let root = resolved?.root, isDirectory(root) { p.currentDirectoryURL = root }
        env["PYTHONUNBUFFERED"] = "1"
        env["PYTHONIOENCODING"] = "utf-8"
        for name in AppID.engineCommandEnv { env.removeValue(forKey: name) }
        env.merge(extraEnv) { _, new in new }
        p.environment = env
        return p
    }

    /// One line for Setup › Engine.
    static var summary: String {
        if overrideCommand != nil { return L10n.t("An override command is in use.") }
        guard let r = resolved else { return L10n.t("Choose the folder that holds the engine (.venv and the kana package).") }
        if r.bundled { return bundledVersion.map { L10n.f("Built in (Python %@).", $0) } ?? L10n.t("Built in.") }
        return usable(r.root) ? r.root.path : L10n.f("No engine in %@.", r.root.path)
    }
}

enum EngineError: LocalizedError {
    case missingPython(String)
    case badDeviceList(String)
    case notFound
    case notAnEngine(String)

    var errorDescription: String? {
        switch self {
        case .missingPython(let path): return L10n.f("Engine not found: %@", path)
        case .notFound: return L10n.t("Engine not found. Choose its folder in Setup.")
        case .notAnEngine(let path): return L10n.f("%@ has no .venv/bin/python with the engine package.", path)
        case .badDeviceList(let detail): return L10n.f("Could not list devices: %@", detail)
        }
    }
}

/// The three In person devices as saved (Prefs.room*Key; empty = the default).
struct RoomDevices: Equatable {
    var mic: String
    var earphones: String
    var speaker: String

    @MainActor static func saved() -> RoomDevices {
        let d = UserDefaults.standard
        return RoomDevices(mic: d.string(forKey: Prefs.roomMicKey) ?? "",
                           earphones: d.string(forKey: Prefs.roomEarphonesKey) ?? "",
                           speaker: d.string(forKey: Prefs.roomSpeakerKey) ?? "")
    }

    /// Names for the engine flags, defaults filled in: the Mac's built-in microphone and
    /// speakers for the room, the system output for the earphones (nil = leave the flag out,
    /// the engine then takes the system default).
    func resolved() -> (mic: String?, earphones: String?, speaker: String?) {
        (mic.isEmpty ? CoreAudioDevices.builtInName(input: true) : mic,
         earphones.isEmpty ? nil : earphones,
         speaker.isEmpty ? CoreAudioDevices.builtInName(input: false) : speaker)
    }

    /// The device each output will really open, for the same-device check.
    func effectiveOutputs() -> (earphones: String?, speaker: String?) {
        let r = resolved()
        let fallback = CoreAudioDevices.defaultOutputName()
        return (r.earphones ?? fallback, r.speaker ?? fallback)
    }

    /// The in-panel refusal when your earphones and the room speaker are one device (your
    /// English would play to the room); nil when they differ or cannot be told apart yet.
    func clash() -> String? {
        let o = effectiveOutputs()
        guard let e = o.earphones, let s = o.speaker, e.lowercased() == s.lowercased() else { return nil }
        return L10n.f("Earphones and room speaker are both \"%@\": the room would hear your English. Pick your earphones.", e)
    }
}

/// Splits a byte stream into lines. Used from a FileHandle's serial readability queue only.
private final class LineSplitter: @unchecked Sendable {
    private var buffer = Data()
    private let onLine: @Sendable (String) -> Void

    init(onLine: @escaping @Sendable (String) -> Void) { self.onLine = onLine }

    func feed(_ data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            if let line = String(data: lineData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !line.isEmpty {
                onLine(line)
            }
        }
    }

    func flush() {
        if let line = String(data: buffer, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !line.isEmpty {
            onLine(line)
        }
        buffer.removeAll()
    }
}

/// Keeps the last few KB of stderr so an unexpected exit can be explained in the panel.
private final class TailBuffer: @unchecked Sendable {
    private var data = Data()
    private let lock = NSLock()

    func append(_ chunk: Data) {
        lock.lock(); defer { lock.unlock() }
        data.append(chunk)
        if data.count > 4096 { data = data.suffix(4096) }
    }

    var lastLine: String? {
        lock.lock(); defer { lock.unlock() }
        let text = String(decoding: data, as: UTF8.self)
        return text.split(whereSeparator: \.isNewline).last.map(String.init)
    }
}

/// The engine child process and everything the panel shows about it.
@MainActor
final class EngineProcess: ObservableObject {
    static let maxRows = 200

    // Lifecycle
    /// A live session's engine runs (Start was pressed). Pass-through does not count.
    @Published private(set) var running = false
    /// The idle pass-through engine runs (`--passthrough`): Meet hears the mic directly.
    @Published private(set) var passingThrough = false
    @Published private(set) var ready = false
    @Published private(set) var talking = false
    @Published private(set) var startedAt: Date?

    // Live data
    @Published private(set) var rows: [TranscriptRow] = []
    @Published private(set) var inState: SessionState = .none
    @Published private(set) var outState: SessionState = .none
    @Published private(set) var usd: Double = 0
    @Published private(set) var lastError: String?
    @Published private(set) var lastErrorFatal = false
    /// The latest `warn` event (meeting devices set the wrong way, …). Not an error: it changes
    /// neither the mark nor the dot. Cleared on dismiss and at Stop; a new warning replaces it.
    @Published private(set) var lastWarning: EngineWarning?
    @Published private(set) var model: String?
    /// Running median onset-to-audio latency per direction ("in"/"out"), from the audio tick.
    @Published private(set) var latencyMs: [String: Double] = [:]
    /// Seconds not sent thanks to voice-activity gating, per direction.
    @Published private(set) var gatedS: [String: Double] = [:]
    /// Last per-utterance latency event per direction: (onset→audio, src final→dst final), ms.
    @Published private(set) var lastUtterance: [String: (Double?, Double?)] = [:]
    /// Set when a start fails with a device problem; the panel opens Setup.
    @Published var needsSetup = false
    /// In person only: where the room microphone goes, from the engine's `room` events
    /// ("listening", "speaking", "settling"); nil in a meeting session or before the first one.
    @Published private(set) var roomState: String?
    /// `ready.mode` of the running session ("meeting" or "room"; nil from an older engine).
    @Published private(set) var sessionMode: String?

    // Devices
    @Published private(set) var inputs: [AudioDevice] = []
    @Published private(set) var outputs: [AudioDevice] = []
    @Published private(set) var devicesError: String?
    @Published private(set) var loadingDevices = false
    /// The device list came from the fake engine.
    @Published private(set) var devicesAreFake = false

    /// The fake test engine is in use (its `ready` model or its device list says so).
    var isFakeEngine: Bool { model == "fake" || devicesAreFake }

    private var process: Process?
    private var stdinHandle: FileHandle?
    /// What the current child is. One child at a time.
    enum Kind { case live, passthrough }
    private var kind: Kind = .live
    /// Runs once the current child has exited and released its devices (Start from
    /// pass-through, or a pass-through restart with new devices).
    private var afterExit: (() -> Void)?
    /// The app is terminating: nothing starts again.
    private var quitting = false
    private var audioByDir: [String: (sent: Double, recv: Double)] = [:]
    /// Cost the engine computed from server-reported tokens, per direction.
    private var engineUsdByDir: [String: Double] = [:]
    /// Directions whose engine cost is itself an estimate (`est`: OpenAI, priced from audio sent).
    private var engineEstDirs: Set<String> = []
    /// True until the engine reports a cost; the footer then shows a seconds-based estimate.
    @Published private(set) var costIsEstimate = true

    /// Engine figures once any arrived; before that a seconds-based estimate (25 tokens per
    /// audio second, $3.50 / 1M in, $21 / 1M out), shown with "est.".
    private func recomputeCost() {
        if !engineUsdByDir.isEmpty {
            costIsEstimate = !engineEstDirs.isEmpty
            usd = engineUsdByDir.values.reduce(0, +)
        } else {
            costIsEstimate = true
            usd = audioByDir.values.reduce(0) { $0 + $1.sent * 0.0000875 + $1.recv * 0.000525 }
        }
    }
    static let jpyPerUSD = 150.0
    private var sawFatal = false
    private var stopRequested = false

    /// From `ready`: models per direction (nil = direction not running) and the register.
    @Published private(set) var inModel: String?
    @Published private(set) var outModel: String?
    @Published private(set) var register: String?

    /// Chip text derived from `ready`: nothing for the default model.
    var engineChip: String? {
        guard let m = model else { return nil }
        if m == "fake" { return L10n.t("fake engine") }
        if m == "gemini-3.8-live" { return L10n.t("fallback model") }
        if m.hasPrefix("gpt-") { return "OpenAI" }
        return nil
    }

    /// Tooltip for the engine chip: model per direction and what the register means.
    var engineTooltip: String {
        var lines: [String] = []
        lines.append("IN: \(inModel ?? L10n.t("not running"))")
        lines.append("OUT: \(outModel ?? L10n.t("not running"))")
        if inModel?.hasPrefix("gpt-") == true || outModel?.hasPrefix("gpt-") == true {
            lines.append(L10n.t("OpenAI: faster start, a voice adapted to the speaker's tone (not yours), no business keigo."))
        } else if register == "business" {
            lines.append(L10n.t("Business keigo: the outbound Japanese uses a stock voice, not yours."))
        } else if register != nil {
            lines.append(L10n.t("Register mirrors yours; your own voice both ways."))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Mark state

    /// The header mark and menu-bar state, kept calm on purpose:
    /// idle = static; Start → connecting (quarter turns) until the sessions first connect;
    /// from then on the whole session is listening (slow breathe), even through reconnects
    /// (those show only as footer text); talking is shown by the talk bar and the menu-bar
    /// bracket, not the mark; fatal → error (one shake, then dimmed). The state changes at
    /// most once per 2 s.
    @Published private(set) var markState: MarkState = .idle
    private var markTimer: Timer?
    private var reachedLive = false
    private var markChangedAt = Date.distantPast
    private var markRecheck: DispatchWorkItem?
    static let markDebounce: TimeInterval = 2

    private func desiredMarkState() -> MarkState {
        if !running { return (lastErrorFatal && lastError != nil) ? .error : .idle }
        if !reachedLive && ready && sessionsConnected { reachedLive = true }
        return reachedLive ? .listening : .connecting
    }

    private func updateMarkState() {
        let new = desiredMarkState()
        guard new != markState else { return }
        let wait = Self.markDebounce - Date().timeIntervalSince(markChangedAt)
        if wait > 0 {
            if markRecheck == nil {
                let item = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        self?.markRecheck = nil
                        self?.updateMarkState()
                    }
                }
                markRecheck = item
                DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: item)
            }
            return
        }
        markState = new
        markChangedAt = Date()
    }

    private var sessionsConnected: Bool {
        let needIn = inModel != nil || model == nil, needOut = outModel != nil || model == nil
        return (!needIn || inState == .connected) && (!needOut || outState == .connected)
            && (inState == .connected || outState == .connected)
    }

    private let prefs: Prefs
    init(prefs: Prefs) { self.prefs = prefs }

    /// Offscreen rendering only (`kana --render-intro`): fills the published state with demo
    /// data without starting a process.
    func loadPreview(rows: [TranscriptRow], running: Bool, live: Bool, talking: Bool = false,
                     inputs: [AudioDevice] = [], outputs: [AudioDevice] = [], fake: Bool = false,
                     roomState: String? = nil, warning: EngineWarning? = nil) {
        self.rows = rows
        self.lastWarning = warning
        self.roomState = roomState
        self.running = running
        self.ready = running
        self.talking = talking
        self.inState = live ? .connected : (running ? .connecting : .none)
        self.outState = self.inState
        self.inputs = inputs
        self.outputs = outputs
        self.devicesAreFake = fake
        self.model = fake ? "fake" : nil
        self.startedAt = running ? Date().addingTimeInterval(-768) : nil
        self.usd = running ? 0.31 : 0
        self.costIsEstimate = false
        self.latencyMs = live ? ["in": 1800, "out": 2100] : [:]
        self.markState = !running ? .idle : (live ? .listening : .connecting)
    }

    // MARK: Start / stop

    /// Start with the panel's saved choices (the same keys as its `@AppStorage`).
    func startWithSavedPrefs() {
        let d = UserDefaults.standard
        start(mic: d.string(forKey: "mic"), spk: d.string(forKey: "spk"),
              inLang: d.string(forKey: "inLang") ?? "en", outLang: d.string(forKey: "outLang") ?? "ja",
              business: d.bool(forKey: "businessKeigo"),
              room: prefs.isRoom ? RoomDevices.saved() : nil)
    }

    /// `room` set: an In person session (`--mode room`) on those devices; `mic` and `spk` are
    /// then not used. Refused before launch when the earphones and the room speaker are one device.
    func start(mic: String?, spk: String?, inLang: String, outLang: String, business: Bool,
               room: RoomDevices? = nil) {
        if let room, let clash = room.clash() {
            showError(clash, fatal: false)
            return
        }
        if process != nil && kind == .passthrough {
            // The pass-through engine holds the devices: quit it, start once it has exited.
            afterExit = { [weak self] in
                self?.start(mic: mic, spk: spk, inLang: inLang, outLang: outLang, business: business, room: room)
            }
            stop()
            return
        }
        guard process == nil else { return }
        afterExit = nil
        // OpenAI takes no instruction, so business keigo is Gemini-only; the engine refuses the combination.
        let openai = prefs.usesOpenAI
        var args = ["--json", "--in", inLang, "--out", outLang,
                    "--register", business && !openai ? "business" : "default"]
        if openai { args += ["--provider", "openai"] }
        if let room {
            let r = room.resolved()
            args += ["--mode", "room"]
            if let m = r.mic { args += ["--room-mic", m] }
            if let e = r.earphones { args += ["--spk", e] }
            if let s = r.speaker { args += ["--room-spk", s] }
        } else {
            if let mic, !mic.isEmpty { args += ["--mic", mic] }
            if let spk, !spk.isEmpty { args += ["--spk", spk] }
        }
        if !prefs.saveTranscripts { args.append("--no-save") }

        // The Keychain key goes into the child's environment, never onto the command line.
        // Without it the engine falls back to .env (python-dotenv does not override).
        var extraEnv: [String: String] = [:]
        if openai {
            if let key = KeychainStore.read(account: KeychainStore.openaiAccount), !key.isEmpty {
                extraEnv["OPENAI_API_KEY"] = key
            }
        } else if let key = KeychainStore.read(account: KeychainStore.geminiAccount), !key.isEmpty {
            extraEnv["GEMINI_API_KEY"] = key
        }

        let p: Process
        do {
            p = try EngineLocation.makeProcess(arguments: args, extraEnv: extraEnv)
        } catch {
            showError(error.localizedDescription, fatal: true)
            needsSetup = true
            return
        }

        let input = wire(p, kind: .live)

        // Reset per-run state.
        rows.removeAll()
        audioByDir.removeAll()
        engineUsdByDir.removeAll()
        engineEstDirs.removeAll()
        costIsEstimate = true
        inModel = nil
        outModel = nil
        register = nil
        reachedLive = false
        latencyMs.removeAll()
        gatedS.removeAll()
        lastUtterance.removeAll()
        needsSetup = false
        usd = 0
        lastError = nil
        lastErrorFatal = false
        lastWarning = nil
        sawFatal = false
        stopRequested = false
        ready = false
        talking = false
        model = nil
        roomState = nil
        sessionMode = nil
        inState = .none   // set by session events; a one-direction run leaves the other at –
        outState = .none

        do {
            try p.run()
        } catch {
            showError(L10n.f("Could not start engine: %@", error.localizedDescription), fatal: true)
            inState = .none; outState = .none
            return
        }
        process = p
        kind = .live
        stdinHandle = input
        running = true
        markTimer?.invalidate()
        markTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateMarkState()
                self?.settleStaleRows()
            }
        }
        updateMarkState()
        startedAt = Date()
    }

    /// Pipes and handlers of a child. Lines are handled as the kind they were spawned as.
    private func wire(_ p: Process, kind: Kind) -> FileHandle {
        let outPipe = Pipe(), inPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardInput = inPipe
        p.standardError = errPipe

        let splitter = LineSplitter { [weak self] line in
            Task { @MainActor in self?.handle(line: line, kind: kind) }
        }
        outPipe.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty {
                h.readabilityHandler = nil
                splitter.flush()
            } else {
                splitter.feed(data)
            }
        }
        let tail = TailBuffer()
        errPipe.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil } else { tail.append(data) }
        }
        p.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus
            let reason = proc.terminationReason
            // Give the stdout reader a moment to deliver the last lines (bye / fatal error).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                MainActor.assumeIsolated {
                    self?.didExit(proc, status: status, reason: reason, stderrTail: tail.lastLine)
                }
            }
        }
        return inPipe.fileHandleForWriting
    }

    // MARK: Pass-through

    /// Pass-through needs both BlackHole drivers and microphone permission (and an engine);
    /// it needs no key. Setup's first-run gating stays as it is.
    static func passthroughPrereqsMet() -> Bool {
        let devices = CoreAudioDevices.all()
        return CoreAudioDevices.find("BlackHole 2ch", in: devices) != nil
            && CoreAudioDevices.find("BlackHole 16ch", in: devices) != nil
            && MicPermission.status == .authorized && EngineLocation.found
    }

    /// Starts pass-through when the app is idle and the pref is on: at launch, after a live
    /// session ends, after Setup's Done, when the pref is turned on. Never after a
    /// pass-through failure by itself, so a broken device cannot cause a restart loop.
    func resumePassthrough() {
        // In person there is no meeting app to pass audio to.
        guard prefs.passthroughWhenIdle, !prefs.isRoom, process == nil, !quitting, !Self.previewMode,
              Self.passthroughPrereqsMet() else { return }
        let d = UserDefaults.standard
        startPassthrough(mic: d.string(forKey: "mic"), spk: d.string(forKey: "spk"))
    }

    private func startPassthrough(mic: String?, spk: String?) {
        guard process == nil else { return }
        var args = ["--json", "--passthrough"]
        if let mic, !mic.isEmpty { args += ["--mic", mic] }
        if let spk, !spk.isEmpty { args += ["--spk", spk] }
        guard let p = try? EngineLocation.makeProcess(arguments: args) else { return }  // Setup explains a missing engine
        let input = wire(p, kind: .passthrough)
        sawFatal = false
        stopRequested = false
        do {
            try p.run()
        } catch {
            showPassthroughError(L10n.f("Pass-through could not start: %@", error.localizedDescription))
            return
        }
        process = p
        kind = .passthrough
        stdinHandle = input
        passingThrough = true
    }

    /// The Online / In person switch moved (only while no live session runs). In person stops a
    /// running pass-through (nothing to pass); back to Online, idle is pass-through again when
    /// the pref is on, as at launch.
    func modeChanged() {
        if prefs.isRoom {
            if process != nil && kind == .passthrough {
                afterExit = nil
                stop()
            }
        } else if process != nil && kind == .passthrough {
            afterExit = { [weak self] in self?.resumePassthrough() }   // still stopping from a quick round trip
        } else {
            resumePassthrough()
        }
        if lastError != nil && !lastErrorFatal { lastError = nil }   // a refused start no longer applies
    }

    /// ••• › Pass audio through when idle was switched.
    func passthroughPrefChanged() {
        if prefs.passthroughWhenIdle {
            resumePassthrough()
        } else if process != nil && kind == .passthrough {
            afterExit = nil
            stop()
        }
    }

    /// The microphone or earphones changed: a running pass-through restarts on the new devices.
    func devicesChanged() {
        guard process != nil, kind == .passthrough else { return }
        if afterExit == nil { afterExit = { [weak self] in self?.resumePassthrough() } }
        stop()
    }

    /// A pass-through failure is shown like a device error, unless an error (for example the
    /// live session's) is already on screen.
    private func showPassthroughError(_ text: String) {
        if lastError == nil { showError(text, fatal: true) }
    }

    /// Asks the engine to quit, then terminates it if it does not exit in time.
    func stop() {
        guard let p = process else { return }
        if kind == .live { lastWarning = nil }   // the warning was about this session
        stopRequested = true
        send(["cmd": "quit"])
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            if p.isRunning { p.terminate() }
        }
    }

    /// Synchronous stop used when the app quits (a live session or pass-through alike).
    func stopForQuit() {
        quitting = true
        afterExit = nil
        guard let p = process else { return }
        stopRequested = true
        send(["cmd": "quit"])
        let deadline = Date().addingTimeInterval(1.5)
        while p.isRunning && Date() < deadline { usleep(50_000) }
        if p.isRunning { p.terminate() }
    }

    func setTalk(_ on: Bool) {
        guard running else { return }
        send(["cmd": "talk", "on": on])
    }

    func toggleTalk() { setTalk(!talking) }

    private func send(_ obj: [String: Any]) {
        guard let h = stdinHandle,
              var data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
        else { return }
        data.append(0x0A)
        try? h.write(contentsOf: data)
    }

    private func didExit(_ p: Process, status: Int32, reason: Process.TerminationReason, stderrTail: String?) {
        guard p === process else { return }
        process = nil
        try? stdinHandle?.close()
        stdinHandle = nil
        let next = afterExit
        afterExit = nil
        if kind == .passthrough {
            passingThrough = false
            if !stopRequested && !sawFatal && !(reason == .exit && status == 0) {
                let detail = stderrTail.map { ": \($0)" } ?? ""
                showPassthroughError(reason == .uncaughtSignal
                    ? L10n.f("Pass-through stopped (signal %d)%@", status, detail)
                    : L10n.f("Pass-through stopped (code %d)%@", status, detail))
            }
            updateMarkState()
            next?()   // Start pressed meanwhile, or new devices; no retry after a failure
            return
        }
        // A live session ended (Stop or a failure): back to pass-through when it is on.
        defer { if let next { next() } else { resumePassthrough() } }
        running = false
        markTimer?.invalidate()
        markTimer = nil
        defer { updateMarkState() }
        ready = false
        talking = false
        roomState = nil
        startedAt = nil
        if inState != .none { inState = .closed }
        if outState != .none { outState = .closed }
        if !stopRequested && !sawFatal && !(reason == .exit && status == 0) {
            let detail = stderrTail.map { ": \($0)" } ?? ""
            showError(reason == .uncaughtSignal
                ? L10n.f("Engine was killed (signal %d)%@", status, detail)
                : L10n.f("Engine exited (code %d)%@", status, detail), fatal: true)
            if Self.isSetupProblem(detail) { needsSetup = true }
        }
    }

    /// Device and key problems that the Setup page can explain.
    static func isSetupProblem(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.contains("device") || t.contains("blackhole") || t.contains("gemini_api_key")
    }

    private func showError(_ text: String, fatal: Bool) {
        lastError = text
        lastErrorFatal = fatal
    }

    func dismissError() { lastError = nil; updateMarkState() }

    func dismissWarning() { lastWarning = nil }

    // MARK: Events

    private func handle(line: String, kind: Kind) {
        guard let data = line.data(using: .utf8),
              let e = try? JSONDecoder().decode(EngineEvent.self, from: data) else {
            return  // stdout is JSON-only by contract; ignore anything else
        }
        defer { updateMarkState() }
        if kind == .passthrough {
            // ready (mode passthrough), error and bye only; never live state.
            if e.ev == "error", e.fatal == true {
                sawFatal = true
                showPassthroughError(L10n.f("Pass-through: %@", e.text ?? L10n.t("unknown error")))
            }
            return
        }
        switch e.ev {
        case "ready":
            ready = true
            model = e.model
            inModel = e.in_model
            outModel = e.out_model
            register = e.register
            sessionMode = e.mode
        case "talk":
            talking = e.on ?? false
        case "room":
            // In person: listening / speaking / settling (Japanese still playing, plus a tail).
            if let s = e.state, ["listening", "speaking", "settling"].contains(s) { roomState = s }
        case "transcript":
            guard let dir = Direction(rawValue: e.dir ?? ""), let text = e.text, !text.isEmpty else { return }
            addTranscript(dir: dir, kind: e.kind ?? "src", text: text,
                          row: e.row, rowText: e.row_text, mergeInto: e.merge_into)
        case "session":
            let state = SessionState(rawValue: e.state ?? "") ?? .none
            if e.dir == "in" { inState = state } else if e.dir == "out" { outState = state }
            if let detail = e.detail, detail.hasPrefix("error") {
                showError(L10n.f("%@ session %@: %@", e.dir?.uppercased() ?? "", state.spoken, detail), fatal: false)
            }
        case "audio":
            if let dir = e.dir {
                audioByDir[dir] = (e.sent_s ?? 0, e.recv_s ?? 0)
                if let u = e.usd { engineUsdByDir[dir] = u }
                if e.est == true { engineEstDirs.insert(dir) }
                recomputeCost()
                if let g = e.gated_s { gatedS[dir] = g }
                if let l = e.latency_ms { latencyMs[dir] = l }
            }
        case "usage":
            if let dir = e.dir, let u = e.usd {
                engineUsdByDir[dir] = u
                if e.est == true { engineEstDirs.insert(dir) }
                recomputeCost()
            }
        case "untranslated":
            if let dir = Direction(rawValue: e.dir ?? ""), let row = e.row,
               let i = rows.firstIndex(where: { $0.dir == dir && $0.key == row }), rows[i].pending {
                rows[i].settled = true
            }
        case "check":
            // The engine's translation check: a note under that row. A later event for the same
            // row replaces the earlier one (the row may have grown since).
            if let dir = Direction(rawValue: e.dir ?? ""), let row = e.row, let checkKind = e.kind,
               let i = rows.firstIndex(where: { $0.dir == dir && $0.key == row }) {
                rows[i].check = RowCheck(kind: checkKind, src: e.src ?? "", expect: e.expect ?? "")
            }
        case "warn":
            // In person shares one microphone by design, so a device warning never applies there.
            guard sessionMode != "room", !prefs.isRoom, let warnKind = e.kind else { return }
            lastWarning = EngineWarning(kind: warnKind, text: e.text ?? "", lang: e.lang,
                                        meetMic: e.meet_mic, meetSpk: e.meet_spk,
                                        inboundSilent: e.inbound_silent)
        case "latency":
            if let dir = e.dir { lastUtterance[dir] = (e.onset_to_audio_ms, e.src_final_to_dst_final_ms) }
        case "saved":
            if let md = e.md, !md.isEmpty { prefs.lastTranscriptMD = md }
        case "error":
            let fatal = e.fatal ?? false
            if fatal { sawFatal = true }
            let text = e.text ?? L10n.t("Unknown engine error")
            showError(text, fatal: fatal)
            if fatal && Self.isSetupProblem(text) { needsSetup = true }
        case "bye":
            break
        default:
            break
        }
    }

    /// Places a transcript line. The engine pairs sources with translations (kana/pairing.py)
    /// and names the row: `row` is the row in this direction, `row_text` that side of it after
    /// the change, and `merge_into` means row `row` was folded into another row.
    /// Events without `row` (an older engine) open or fill rows in order.
    private func addTranscript(dir: Direction, kind: String, text: String,
                               row: Int?, rowText: String?, mergeInto: Int?) {
        guard let row else { return addTranscriptInOrder(dir: dir, kind: kind, text: text) }
        if let into = mergeInto {
            rows.removeAll { $0.dir == dir && $0.key == row }
            if let i = rows.firstIndex(where: { $0.dir == dir && $0.key == into }) {
                rows[i].src = rowText ?? joined(rows[i].src, text)
                rows[i].updatedAt = Date()
            }
            return
        }
        if let i = rows.firstIndex(where: { $0.dir == dir && $0.key == row }) {
            if kind == "dst" {
                rows[i].dst = rowText ?? joined(rows[i].dst, text)
            } else {
                rows[i].src = rowText ?? joined(rows[i].src, text)
            }
            rows[i].updatedAt = Date()
        } else {
            let side = rowText ?? text
            rows.append(TranscriptRow(dir: dir, src: kind == "dst" ? "" : side, dst: kind == "dst" ? side : "",
                                      key: row))
        }
        trimRows()
    }

    private func joined(_ a: String, _ b: String) -> String { a.isEmpty ? b : a + " " + b }

    /// Backstop for `untranslated` (an older engine, or an utterance closed by the next onset):
    /// a row still waiting `pendingGiveUp` seconds after its source last changed, once a newer
    /// row exists in its direction, is settled. While a row waits only its source changes, so
    /// `updatedAt` is when its source was last finalised. Driven by the 0.5 s state timer.
    static let pendingGiveUp: TimeInterval = 10

    private func settleStaleRows(now: Date = Date()) {
        var newerIn: Set<Direction> = []
        for i in rows.indices.reversed() {
            let r = rows[i]
            if r.pending && !r.src.isEmpty && newerIn.contains(r.dir)
                && now.timeIntervalSince(r.updatedAt) >= Self.pendingGiveUp {
                rows[i].settled = true
            }
            newerIn.insert(r.dir)
        }
    }

    private func trimRows() {
        if rows.count > Self.maxRows { rows.removeFirst(rows.count - Self.maxRows) }
    }

    /// Fallback for events without row ids: a `src` opens a row; a `dst` fills the oldest row
    /// in that direction still missing its translation.
    private func addTranscriptInOrder(dir: Direction, kind: String, text: String) {
        if kind == "dst" {
            if let i = rows.firstIndex(where: { $0.dir == dir && $0.dst.isEmpty }) {
                rows[i].dst = text
                rows[i].updatedAt = Date()
            } else {
                rows.append(TranscriptRow(dir: dir, src: "", dst: text))
            }
        } else {
            if let i = rows.lastIndex(where: { $0.dir == dir }), rows[i].src.isEmpty {
                rows[i].src = text
                rows[i].updatedAt = Date()
            } else {
                rows.append(TranscriptRow(dir: dir, src: text, dst: ""))
            }
        }
        trimRows()
    }

    // MARK: Devices

    /// Offscreen rendering: never spawn the engine.
    static var previewMode = false

    func refreshDevices() {
        guard !loadingDevices, !Self.previewMode else { return }
        loadingDevices = true
        devicesError = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Self.listDevices()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.loadingDevices = false
                    switch result {
                    case .success(let list):
                        self.inputs = list.inputs
                        self.devicesAreFake = list.fake ?? false
                        self.outputs = list.outputs
                    case .failure(let err):
                        self.devicesError = err.localizedDescription
                    }
                }
            }
        }
    }

    nonisolated private static func listDevices() -> Result<DeviceList, Error> {
        do {
            let p = try EngineLocation.makeProcess(arguments: ["--list-devices", "--json"])
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            p.standardInput = FileHandle.nullDevice
            try p.run()
            // Read before waiting so a large output cannot block the child on a full pipe.
            let data = out.fileHandleForReading.readDataToEndOfFile()
            let errData = err.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let text = String(decoding: data, as: UTF8.self)
            for line in text.split(whereSeparator: \.isNewline) {
                if let d = line.data(using: .utf8),
                   let list = try? JSONDecoder().decode(DeviceList.self, from: d) {
                    return .success(list)
                }
            }
            let errLine = String(decoding: errData, as: UTF8.self)
                .split(whereSeparator: \.isNewline).last.map(String.init)
            return .failure(EngineError.badDeviceList(errLine ?? L10n.f("no JSON on stdout (exit %d)", p.terminationStatus)))
        } catch {
            return .failure(error)
        }
    }
}
