import AppKit
import SwiftUI

/// Language presets: the meeting language Meet hears, paired with English for you. All BCP-47.
enum LanguagePresets {
    static let english = "en"
    static let meeting = ["ja", "zh", "ko", "es", "fr", "de", "hi", "ta"]

    /// The language's own name (English, 日本語, 中文, 한국어 …).
    static func name(_ code: String) -> String {
        let base = code.split(separator: "-").first.map(String.init) ?? code
        let n = Locale(identifier: base).localizedString(forLanguageCode: base) ?? code
        return n.prefix(1).uppercased() + n.dropFirst()
    }

    /// The language's name in the UI language (Japanese / 日本語), for sentences such as the
    /// meeting-devices warning. Falls back to the code.
    static func nameInUI(_ code: String) -> String {
        let base = code.split(separator: "-").first.map(String.init) ?? code
        return Locale(identifier: L10n.lang).localizedString(forLanguageCode: base) ?? code
    }

    static func isValid(_ tag: String) -> Bool {
        tag.range(of: #"^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8})*$"#, options: .regularExpression) != nil
    }
}

/// The interpreter panel from design/kana-design.html: 440 × 720, opaque dark.
struct PanelView: View {
    @EnvironmentObject private var engine: EngineProcess
    @EnvironmentObject private var hotkey: Hotkey
    @EnvironmentObject private var prefs: Prefs
    @EnvironmentObject private var actions: AppActions
    @StateObject private var setup = SetupModel()

    @AppStorage("mic") private var mic = ""
    @AppStorage("spk") private var spk = ""
    @AppStorage("inLang") private var inLang = "en"
    @AppStorage("outLang") private var outLang = "ja"
    @AppStorage("businessKeigo") private var businessKeigo = false
    // In person devices (Prefs.room*Key), kept apart from the Online pair above.
    @AppStorage("roomMic") private var roomMic = ""
    @AppStorage("roomEarphones") private var roomEarphones = ""
    @AppStorage("roomSpeaker") private var roomSpeaker = ""
    @Environment(\.kanaModeProgress) private var fixedModeProgress

    @State private var showSetup = false
    @State private var setupDismissed = false
    @State private var customOpen = false
    @State private var customIn = ""
    @State private var customOut = ""
    /// The Mac's built-in speakers (the room speaker's default), looked up when the panel opens.
    @State private var macSpeakers: String?

    static let size = CGSize(width: 440, height: 720)

    // Opening intro (from idle). The window opens compact (440 × 220) with the mark centred
    // and tracing itself; then the window grows to full height, anchored at the top, while the
    // mark flies into its header slot and the content fades up. The window frame is animated
    // by StatusController on the same clock; the content here is laid out at full height and
    // clipped by the window, so nothing reflows while it grows.
    static let compactHeight: CGFloat = 220
    static let growStart: Double = 1.10      // design trace 0–0.99 s, short hold, then grow
    static let growDuration: Double = 0.35   // grow + move + fade-up 0.75–1.10 s
    static var introLength: Double { growStart + growDuration }

    @State private var introRunning = false
    @State private var introT0 = Date.distantPast
    @State private var headerMarkFrame = CGRect(x: 20, y: 26, width: 24, height: 24)
    @Environment(\.kanaIntroTime) private var fixedIntroTime
    private let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    /// Mode progress: 0 Online, 1 In person (a fixed value in between only in renders).
    private var modeP: Double { fixedModeProgress ?? (prefs.isRoom ? 1 : 0) }
    /// In person, for labels and device rows (they swap as soon as the switch is clicked).
    private var room: Bool { prefs.isRoom }
    /// The chrome accent: brand red Online, #7C8CFF In person.
    private var chrome: Color { Theme.chrome(modeP) }

    struct IntroFrame {
        var markOpacity = 1.0            // the mark fades in first
        var trace1 = 1.0, trace2 = 1.0   // how much of each bracket is drawn (design k-trace)
        var move = 1.0                   // 0 → 1 while the window grows and the mark flies
        var content = 1.0                // opacity of everything but the header mark
        var markInHeader = true
        var active = false
    }

    /// The intro at time t (s), from the design handoff's trace motion (k-trace, 1.8 s,
    /// cubic-bezier(.6,0,.3,1)): the white bracket draws itself over 0–35 % (0–0.63 s), the red
    /// one over 20–55 % (0.36–0.99 s); a short hold, then the mark flies into the header while
    /// the window grows.
    static func introFrame(_ t: Double, reduceMotion: Bool) -> IntroFrame {
        if reduceMotion { return IntroFrame(content: min(max(t / 0.15, 0), 1), active: true) }
        func c(_ x: Double) -> Double { min(max(x, 0), 1) }
        let e = CubicBezier.trace
        let move = CubicBezier.trace(c((t - growStart) / growDuration))
        return IntroFrame(trace1: e(c(t / 0.63)), trace2: e(c((t - 0.36) / 0.63)),
                          move: move, content: move, markInHeader: t >= introLength, active: true)
    }

    /// Window height during the intro (also used to render frames offscreen).
    static func introHeight(_ t: Double) -> CGFloat {
        let p = CubicBezier.trace(min(max((t - growStart) / growDuration, 0), 1))
        return compactHeight + (size.height - compactHeight) * p
    }

    private func startIntro(_ d: Date) {
        introT0 = d
        introRunning = true
        DispatchQueue.main.asyncAfter(deadline: d.addingTimeInterval(reduceMotion ? 0.2 : Self.introLength + 0.05).dispatchTime) {
            if introT0 == d { introRunning = false }
        }
    }

    var body: some View {
        let animating = introRunning && fixedIntroTime == nil
        TimelineView(.animation(paused: !animating)) { ctx in
            let t = fixedIntroTime ?? ctx.date.timeIntervalSince(introT0)
            let f = (introRunning || fixedIntroTime != nil)
                ? Self.introFrame(t, reduceMotion: reduceMotion && fixedIntroTime == nil) : IntroFrame()
            Group {
                if showSetup {
                    SetupView(model: setup) {
                        showSetup = false
                        setupDismissed = true
                        engine.resumePassthrough()   // drivers or mic permission may be in place now
                    }
                        .opacity(f.content)
                } else {
                    main(f)
                }
            }
            .padding(20)
            .frame(width: Self.size.width, height: Self.size.height, alignment: .top)
            .overlay(alignment: .topLeading) {
                if f.active && !(reduceMotion && fixedIntroTime == nil) { introMark(f) }
            }
            // The window (not this view) decides the visible height; keep everything top-aligned.
            .frame(width: Self.size.width, height: fixedIntroTime.map { Self.introHeight($0) }, alignment: .top)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(RoundedRectangle(cornerRadius: 18).fill(Theme.bg))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.line))
            .clipShape(RoundedRectangle(cornerRadius: 18))
        }
        .coordinateSpace(name: "kanaPanel")
        .onPreferenceChange(HeaderMarkKey.self) { headerMarkFrame = $0 }
        .foregroundStyle(Theme.text)
        .font(Theme.ui(13))
        .environment(\.colorScheme, .dark)
        .onAppear {
            panelOpened()
            if let d = actions.introStart, Date().timeIntervalSince(d) < 0.5 { startIntro(d) }
        }
        .onChange(of: actions.introStart) { _, d in if let d { startIntro(d) } else { introRunning = false } }
        .onReceive(NotificationCenter.default.publisher(for: .kanaPanelDidOpen)) { _ in panelOpened() }
        .onChange(of: engine.needsSetup) { _, need in if need { showSetup = true } }
        .onChange(of: mic) { _, _ in engine.devicesChanged() }
        .onChange(of: spk) { _, _ in engine.devicesChanged() }
        .onChange(of: actions.setupRequested) { _, req in
            if req { showSetup = true; actions.setupRequested = false }
        }
    }

    /// The mark: 96 pt centred in the compact window, rolling, then easing into the header slot.
    private func introMark(_ f: IntroFrame) -> some View {
        let start = CGPoint(x: Self.size.width / 2, y: Self.compactHeight / 2)
        let end = CGPoint(x: headerMarkFrame.midX, y: headerMarkFrame.midY)
        let size = 96 + (24 - 96) * f.move
        let center = CGPoint(x: start.x + (end.x - start.x) * f.move, y: start.y + (end.y - start.y) * f.move)
        var frame = MarkGeometry.Frame()
        frame.trim1 = 0...f.trace1
        frame.trim2 = 0...f.trace2
        let stroke = 20 + (26 - 20) * f.move
        return Canvas { gc, _ in
            var g = gc
            MarkGeometry.draw(in: &g, size: size, frame: frame, color1: .white, color2: Theme.accent, strokeWidth: stroke)
        }
        .frame(width: size, height: size)
        .rotationEffect(.degrees(180 * modeP * f.move))   // In person lands flipped, like the header mark
        .position(center)
        .allowsHitTesting(false)
        .opacity(f.markInHeader ? 0 : f.markOpacity)
    }

    private func main(_ f: IntroFrame) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            header(f)
            Group {
                if engine.isFakeEngine { fakeBanner }
                talkBar
                if !hotkey.trusted { accessibilityNotice }
                if let err = engine.lastError { errorCard(err) }
                if !engine.running { deviceFields }
                languageCard
                // Online only: In person shares one microphone, so a device warning never applies.
                if !room, let warning = engine.lastWarning { warningCard(warning) }
                if engine.rows.isEmpty && !engine.running {
                    emptyState
                } else {
                    transcript
                }
                footer
            }
            .opacity(f.content)
            .offset(y: 8 * (1 - f.content))
        }
    }

    private func panelOpened() {
        if !EngineProcess.previewMode { macSpeakers = CoreAudioDevices.builtInName(input: false) }
        engine.refreshDevices()
        hotkey.recheck()
        setup.refresh()
        // The main panel never nags about BlackHole; Setup lists it. Setup opens by itself
        // when a start fails with a device or key error (engine.needsSetup), and on the first
        // open of a launch while something a new user must do is still missing (drivers, key,
        // microphone, engine). Done dismisses it until the next launch.
        if !setupDismissed && !engine.running && EngineLocation.overrideCommand == nil && !EngineProcess.previewMode
            && setup.needsFirstRun(accessibility: hotkey.trusted) {
            showSetup = true
        }
    }

    // MARK: Header

    private func header(_ f: IntroFrame) -> some View {
        // One row: mark, state dot, Online | In person, EN | JP … actions. The wordmark gave its
        // room to the mode switch (the mark is the logo; the menu bar and Setup still name kana).
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                KanaMark(state: engine.markState, size: 24)
                    .modeFlip(modeP)
                    .opacity(f.markInHeader ? 1 : 0)
                    .background(GeometryReader { g in
                        Color.clear.preference(key: HeaderMarkKey.self, value: g.frame(in: .named("kanaPanel")))
                    })
                    .help(Theme.name)
                StatePill(live: engine.running, passing: engine.passingThrough, ring: chrome)
                    .fixedSize()
                    .help(StatePill(live: engine.running, passing: engine.passingThrough).word
                          + (engine.model == nil ? "" : "\n" + engine.engineTooltip))
                ModeSwitch()
                    .opacity(f.content)
                LangSwitch()
                    .padding(.leading, 2)
                    .opacity(f.content)
            }
            Spacer(minLength: 6)
            HStack(spacing: 0) {
                overflowMenu
                Button {
                    actions.minimize()
                } label: {
                    Image(systemName: "minus").font(.system(size: 13, weight: .semibold))
                }
                .buttonStyle(IconButtonStyle(size: 26))
                .help(L10n.t("Minimize"))
                Button {
                    actions.quit()
                } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(IconButtonStyle(size: 26))
                .keyboardShortcut("q")
                .help(L10n.t("Quit kana"))
                .padding(.trailing, 4)
                if engine.running {
                    Button(L10n.t("Stop")) { engine.stop() }
                        .buttonStyle(GhostButtonStyle(square: true))
                        .fixedSize()
                        .keyboardShortcut(.cancelAction)
                } else {
                    Button(L10n.t("Start")) {
                        engine.start(mic: mic, spk: spk, inLang: inLang, outLang: outLang, business: businessKeigo,
                                     room: prefs.isRoom ? RoomDevices(mic: roomMic, earphones: roomEarphones, speaker: roomSpeaker) : nil)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .fixedSize()
                    .keyboardShortcut(.defaultAction)
                }
            }
            .opacity(f.content)
        }
    }

    private var overflowMenu: some View {
        Menu {
            Toggle(L10n.t("Visible in screen share"), isOn: $prefs.visibleInShare)
            Toggle(L10n.t("Save transcripts"), isOn: $prefs.saveTranscripts)
            if !prefs.isRoom {   // In person has no meeting audio to keep on
                Toggle(L10n.t("Keep Meet audio on when not translating"), isOn: Binding(
                    get: { prefs.passthroughWhenIdle },
                    set: { prefs.passthroughWhenIdle = $0; engine.passthroughPrefChanged() }))
            }
            Divider()
            Picker(L10n.t("Talk key"), selection: $prefs.talkKey) {
                ForEach(TalkKey.allCases) { Text($0.title).tag($0) }
            }
            Divider()
            Picker(L10n.t("Engine"), selection: $prefs.engineProvider) {
                Text(L10n.t("Gemini · your own voice")).tag("gemini")
                Text(L10n.t("OpenAI · faster, no business keigo")).tag("openai")
            }
            .disabled(engine.running)
            Picker(L10n.t("Language"), selection: $prefs.language) {
                Text(L10n.t("System")).tag(L10n.Choice.system)
                Text(verbatim: "English").tag(L10n.Choice.en)
                Text(verbatim: "日本語").tag(L10n.Choice.ja)
            }
            Divider()
            Button(L10n.t("Open Last Transcript")) { actions.openLastTranscript() }
                .disabled(actions.lastTranscriptURL == nil)
            Button(L10n.t("Transcripts Folder")) { actions.openTranscriptsFolder() }
            Divider()
            Button(L10n.t("Setup…")) { showSetup = true }
            Divider()
            Button(L10n.t("Quit kana")) { actions.quit() }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.text3)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(minWidth: 26, minHeight: 28)
        .help(L10n.t("More"))
    }

    // MARK: Talk bar

    @ViewBuilder
    private var talkBar: some View {
        if engine.passingThrough && !engine.running { passthroughBar } else { liveTalkBar }
    }

    /// Pass-through: no talk key, and the plain truth about the microphone.
    private var passthroughBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "mic")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.text4)
            Text(L10n.t("Meet hears your mic directly · mute in Meet"))
                .font(Theme.ui(14, 500))
                .foregroundStyle(Theme.text4)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 52, maxHeight: 52)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.line))
        .help(L10n.t("Not translating. Audio goes straight through: Meet hears your microphone as if kana were not there, so mute in Meet. Start swaps in the interpreter."))
    }

    private var liveTalkBar: some View {
        let on = engine.talking
        let enabled = engine.running && engine.ready
        return Button {
            engine.toggleTalk()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "mic")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(on ? chrome : Theme.text4)
                if on {
                    Text(L10n.f("Talking · %@ → %@", LanguagePresets.name(inLang), LanguagePresets.name(outLang)))
                        .font(Theme.ui(15, 600))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                } else if room {
                    roomTalkText.modeSwap()
                } else {
                    Text(L10n.t("Press to talk"))
                        .font(Theme.ui(15, 500))
                        .foregroundStyle(Theme.text4)
                        .modeSwap()
                }
                Spacer(minLength: 4)
                if on {
                    LevelMeter(color: chrome)
                } else if !room {
                    Text(hotkey.hint)
                        .font(Theme.ui(12))
                        .foregroundStyle(Theme.text3)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.c(0x2E2E33)))
                }
                if room, engine.running, let state = engine.roomState { roomStateChip(state) }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 52, maxHeight: 52)
            .background(RoundedRectangle(cornerRadius: 14).fill(on ? chrome.opacity(0.12) : Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(on ? chrome : Theme.line))
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(enabled ? talkHelp : L10n.t("Start a session first"))
    }

    /// In person, talk off: "Hold ⌥ right to speak to the room" over "Listening pauses while
    /// your Japanese plays" (the chosen talk key, as in the Online hint).
    private var roomTalkText: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(prefs.talkKey.isModifier ? L10n.f("Hold %@ to speak to the room", hotkey.hint)
                 : L10n.f("Press %@ to speak to the room", hotkey.hint))
                .font(Theme.ui(14, 500))
                .foregroundStyle(engine.running ? Theme.text2 : Theme.text4)
            Text(outLang.lowercased().hasPrefix("ja") ? L10n.t("Listening pauses while your Japanese plays")
                 : L10n.t("Listening pauses while your translation plays"))
                .font(Theme.ui(11))
                .foregroundStyle(Theme.text4)
        }
        .lineLimit(1)
    }

    /// The `room` event's state word beside the talk bar: Listening / Speaking / Settling….
    private func roomStateChip(_ state: String) -> some View {
        let word: String
        switch state {
        case "speaking": word = L10n.t("Speaking")
        case "settling": word = L10n.t("Settling…")
        default: word = L10n.t("Listening")
        }
        return Text(word)
            .font(Theme.ui(11, 600))
            .foregroundStyle(state == "listening" ? Theme.text2 : chrome)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(chrome.opacity(state == "listening" ? 0.08 : 0.14)))
            .overlay(Capsule().strokeBorder(chrome.opacity(0.45)))
            .id(state)
            .transition(.opacity)
            .animation(.easeOut(duration: 0.15), value: state)
            .help(state == "settling" ? L10n.t("Your translation is still playing to the room; listening resumes after it.") : word)
    }

    private var talkHelp: String {
        prefs.talkKey.isModifier
            ? L10n.f("Toggle talking, or hold %@ to talk and tap it to toggle", hotkey.hint)
            : L10n.f("Toggle talking (%@)", hotkey.hint)
    }

    // MARK: Warning cards

    /// Shown whenever the fake test engine is in use, so test data is never mistaken for real.
    private var fakeBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.accent)
            Text(L10n.t("FAKE ENGINE — test data, not your devices"))
                .font(Theme.ui(12, 600))
                .foregroundStyle(Theme.alertTitle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .alertCard()
    }

    private var accessibilityNotice: some View {
        HStack(spacing: 10) {
            Image(systemName: "keyboard")
                .foregroundStyle(Theme.text2)
            Text(L10n.t("Hotkey needs Accessibility access."))
                .foregroundStyle(Theme.text2)
            Spacer()
            Button(L10n.t("Open Settings")) { hotkey.requestAccess() }
                .buttonStyle(SmallButtonStyle())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .surfaceCard()
    }

    @ViewBuilder
    private func errorCard(_ text: String) -> some View {
        if engine.lastErrorFatal {
            alertRow(title: L10n.t("Engine stopped"), detail: text) {
                Button {
                    engine.dismissError()
                } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(IconButtonStyle(color: Theme.alertText))
                .help(L10n.t("Dismiss"))
            }
        } else {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(Theme.text3)
                Text(text)
                    .foregroundStyle(Theme.text2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
                Button {
                    engine.dismissError()
                } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(IconButtonStyle())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .surfaceCard()
        }
    }

    /// A `warn` event: styled like a non-fatal error (it is advice, not a failure), placed
    /// directly above the transcript the warning is about.
    private func warningCard(_ w: EngineWarning) -> some View {
        let text = Self.warningText(w)
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(Theme.text3)
            Text(text)
                .font(Theme.text(text, size: 13))
                .foregroundStyle(Theme.text2)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            Button {
                engine.dismissWarning()
            } label: {
                Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(IconButtonStyle())
            .help(L10n.t("Dismiss"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .surfaceCard()
    }

    /// The app's own sentence for kinds it knows (so the Japanese UI gets Japanese), the
    /// engine's English `text` for any other kind.
    static func warningText(_ w: EngineWarning) -> String {
        if w.kind == "meet_devices", let mic = w.meetMic, let spk = w.meetSpk {
            let language = LanguagePresets.nameInUI(w.lang ?? "ja")
            return L10n.f("The meeting's %@ is reaching your microphone, not kana's capture. In the meeting app set Microphone to \"%@\" and Speakers to \"%@\".",
                          language, mic, spk)
        }
        return w.text
    }

    private func alertRow<A: View>(title: String, detail: String, @ViewBuilder action: () -> A) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "xmark.circle")
                .font(.system(size: 16))
                .foregroundStyle(Theme.accent)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.ui(13, 600))
                    .foregroundStyle(Theme.alertTitle)
                Text(detail)
                    .font(Theme.ui(12))
                    .foregroundStyle(Theme.alertText)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
            action()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .alertCard()
    }

    // MARK: Devices

    @ViewBuilder
    private var deviceFields: some View {
        if room {
            // In person: the room microphone, your earphones (never the room speaker), the room speaker.
            VStack(spacing: 8) {
                field(L10n.t("Room microphone"), selection: $roomMic, devices: engine.inputs,
                      labelWidth: 120, defaultLabel: L10n.t("Mac's microphone"))
                field(L10n.t("Your earphones"), selection: $roomEarphones, devices: engine.outputs,
                      labelWidth: 120, excluding: roomSpeakerName)
                field(L10n.t("Room speaker"), selection: $roomSpeaker, devices: engine.outputs,
                      labelWidth: 120, defaultLabel: L10n.t("Mac's speakers"))
            }
            .modeSwap()
        } else {
            VStack(spacing: 8) {
                field(L10n.t("Microphone"), selection: $mic, devices: engine.inputs)
                field(L10n.t("Earphones"), selection: $spk, devices: engine.outputs)
            }
            .modeSwap()
        }
    }

    /// The room speaker as chosen, or the Mac's speakers it defaults to; left out of the earphones list.
    private var roomSpeakerName: String? { roomSpeaker.isEmpty ? macSpeakers : roomSpeaker }

    private func field(_ label: String, selection: Binding<String>, devices: [AudioDevice],
                       labelWidth: CGFloat = 96, defaultLabel: String? = nil, excluding: String? = nil) -> some View {
        let names = Array(Set(devices.map(\.name).filter {
            !$0.localizedCaseInsensitiveContains("BlackHole") && $0.caseInsensitiveCompare(excluding ?? "") != .orderedSame
        })).sorted()
        return HStack(spacing: 10) {
            Text(label)
                .foregroundStyle(Theme.text3)
                .lineLimit(1)
                .frame(width: labelWidth, alignment: .leading)
            Menu {
                Button(defaultLabel ?? L10n.t("System default")) { selection.wrappedValue = "" }
                if !names.isEmpty { Divider() }
                ForEach(names, id: \.self) { n in
                    Button(engine.devicesAreFake ? L10n.f("%@ (fake)", n) : n) { selection.wrappedValue = n }
                }
            } label: {
                HStack {
                    Text(selectionLabel(selection.wrappedValue, names, defaultLabel: defaultLabel, excluded: excluding))
                        .foregroundStyle(engine.devicesAreFake ? Theme.text4 : Theme.text)
                        // Inter ships no italic, so fake names use the system italic.
                        .font(engine.devicesAreFake ? .system(size: 13).italic() : Theme.ui(13))
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.text3)
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 34)
                .surfaceCard(radius: 10, border: Theme.lineInput)
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
        }
    }

    private func selectionLabel(_ value: String, _ names: [String], defaultLabel: String? = nil, excluded: String? = nil) -> String {
        if value.isEmpty { return defaultLabel ?? L10n.t("System default") }
        if let excluded, value.caseInsensitiveCompare(excluded) == .orderedSame { return L10n.f("%@ (the room speaker)", value) }
        return names.contains(value) ? value : L10n.f("%@ (not found)", value)
    }

    // MARK: Languages

    private var languageCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                presetsMenu { side(L10n.t("You hear"), LanguagePresets.name(inLang), trailing: false) }
                Button {
                    swap(&inLang, &outLang)
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 40, height: 40)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface2))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.lineStrong))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(engine.running)
                .help(L10n.t("Swap languages"))
                presetsMenu {
                    side(theyHear, LanguagePresets.name(outLang), trailing: true)
                }
            }
            if customOpen { customLanguages }
            if outLang.lowercased().hasPrefix("ja") { registerRow }
            if let err = engine.devicesError {
                Text(err).font(Theme.ui(12)).foregroundStyle(Theme.alertText)
            }
        }
    }

    /// The other side's card label: "Meet hears" Online, "The room hears" In person.
    private var theyHear: String {
        let business = engine.register == "business"
        if room { return business ? L10n.t("The room hears · business keigo") : L10n.t("The room hears") }
        return business ? L10n.t("Meet hears · business keigo") : L10n.t("Meet hears")
    }

    private func side(_ label: String, _ value: String, trailing: Bool) -> some View {
        VStack(alignment: trailing ? .trailing : .leading, spacing: 2) {
            Text(label)
                .font(Theme.ui(11))
                .foregroundStyle(Theme.text4)
                .lineLimit(1)
                .id(label)
                .modeSwap()
            Text(value)
                .font(Theme.text(value, size: 13, weight: 500))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 50, maxHeight: 50, alignment: trailing ? .trailing : .leading)
        .surfaceCard(radius: 10)
        .contentShape(Rectangle())
    }

    private func presetsMenu<L: View>(@ViewBuilder label: () -> L) -> some View {
        Menu {
            ForEach(LanguagePresets.meeting, id: \.self) { code in
                Button {
                    inLang = LanguagePresets.english
                    outLang = code
                    customOpen = false
                } label: {
                    let current = inLang == LanguagePresets.english && outLang == code
                    // Language names in their own language, so the same in both UIs.
                    Text(verbatim: "\(LanguagePresets.name(code)) ⇄ English  (\(code)/en)\(current ? "  ✓" : "")")
                }
            }
            Divider()
            Button(L10n.t("Custom…")) {
                customIn = inLang
                customOut = outLang
                customOpen = true
            }
        } label: {
            label()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .disabled(engine.running)
        .help(L10n.t("Language pair"))
    }

    private var customLanguages: some View {
        HStack(spacing: 8) {
            TextField(L10n.t("You hear"), text: $customIn)
                .textFieldStyle(.plain)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .surfaceCard(radius: 10, border: Theme.lineInput)
            TextField(room ? L10n.t("The room hears") : L10n.t("Meet hears"), text: $customOut)
                .textFieldStyle(.plain)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .surfaceCard(radius: 10, border: Theme.lineInput)
            Button(L10n.t("Apply")) {
                inLang = customIn.trimmingCharacters(in: .whitespaces)
                outLang = customOut.trimmingCharacters(in: .whitespaces)
                customOpen = false
            }
            .buttonStyle(SmallButtonStyle())
            .disabled(!LanguagePresets.isValid(customIn.trimmingCharacters(in: .whitespaces))
                      || !LanguagePresets.isValid(customOut.trimmingCharacters(in: .whitespaces)))
            Button {
                customOpen = false
            } label: {
                Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(IconButtonStyle())
        }
    }

    /// Compact, right-aligned: "Business keigo" and a mini switch; the stock-voice note is the tooltip.
    private var registerRow: some View {
        HStack(spacing: 6) {
            Spacer()
            Text(L10n.t("Business keigo"))
                .font(Theme.ui(11))
                .foregroundStyle(Theme.text3)
            Toggle(L10n.t("Business keigo"), isOn: $businessKeigo)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(Theme.accent)
                .disabled(engine.running || prefs.usesOpenAI)
        }
        .opacity(prefs.usesOpenAI ? 0.5 : 1)
        .help(prefs.usesOpenAI
              ? L10n.t("Business keigo needs the Gemini engine (••• › Engine): OpenAI takes no instruction.")
              : L10n.t("Business keigo: polite Japanese guaranteed, but the outbound voice is a stock voice, not yours."))
    }

    // MARK: Transcript

    private var emptyState: some View {
        VStack(spacing: 10) {
            Spacer(minLength: 0)
            Canvas { gc, size in
                var g = gc
                MarkGeometry.draw(in: &g, size: size.width, frame: .init(), color1: Theme.text4, color2: Theme.text4)
            }
            .frame(width: 40, height: 40)
            .opacity(0.5)
            Text(L10n.t("Press Start to begin interpreting"))
                .foregroundStyle(Theme.text3)
            Text(L10n.t("Transcripts appear here, original beside translation."))
                .font(Theme.ui(12))
                .foregroundStyle(Theme.text4)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) { Rectangle().fill(Theme.lineSoft).frame(height: 1) }
    }

    private var transcript: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.t("Transcript"))
                Spacer()
                HStack(spacing: 14) {
                    Text(room ? L10n.t("↓ from the room") : L10n.t("↓ from Meet"))
                    Text(L10n.t("↑ from you"))
                }
            }
            .font(Theme.ui(12))
            .foregroundStyle(Theme.text4)
            .padding(.top, 12)
            .overlay(alignment: .top) { Rectangle().fill(Theme.lineSoft).frame(height: 1) }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if engine.rows.isEmpty {
                            Text(L10n.t("Listening…"))
                                .foregroundStyle(Theme.text4)
                                .frame(maxWidth: .infinity, minHeight: 120)
                        }
                        ForEach(engine.rows) { row in
                            TranscriptRowView(row: row).id(row.id)
                        }
                    }
                }
                .scrollIndicators(.never)
                .onChange(of: engine.rows.last?.id) { _, id in
                    guard let id else { return }
                    withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id, anchor: .bottom) }
                }
                .onChange(of: engine.rows.last?.dst) { _, _ in
                    if let id = engine.rows.last?.id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    // MARK: Footer

    private var footer: some View {
        ZStack {
            HStack(spacing: 10) {
                costChip
                Spacer(minLength: 4)
                HStack(spacing: 12) {
                    stream("IN", engine.inState, engine.latencyMs["in"])
                    stream("OUT", engine.outState, engine.latencyMs["out"])
                }
            }
            CreditLine()
        }
        .font(Theme.ui(12))
        .foregroundStyle(Theme.text3)
        .padding(.top, 12)
        .overlay(alignment: .top) { Rectangle().fill(Theme.lineSoft).frame(height: 1) }
    }

    /// The running cost as a small chip: a yen glyph and the amount, nothing else on the face.
    private var costChip: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            HStack(spacing: 3) {
                Image(systemName: "yensign")
                    .font(.system(size: 9, weight: .bold))
                Text(costLine(now: ctx.date))
                    .monospacedDigit()
                    .font(Theme.ui(12, 600))
            }
            .foregroundStyle(engine.running ? Theme.text : Theme.text3)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(Theme.surface))
            .overlay(Capsule().strokeBorder(Theme.c(0x2A2A2F)))
        }
        .help(costTooltip)
    }

    /// Footer shows the yen only ("¥13"); time, dollars and the silence saved are in its tooltip.
    private func costLine(now: Date) -> String {
        let jpy = "\(Int((engine.usd * EngineProcess.jpyPerUSD).rounded()))"
        let est = engine.running && engine.costIsEstimate ? " " + L10n.t("est.") : ""
        return jpy + est
    }

    private func costDetail(now: Date) -> String {
        let secs = engine.startedAt.map { max(0, Int(now.timeIntervalSince($0))) } ?? 0
        let time = String(format: "%d:%02d", secs / 60, secs % 60)
        let usd = String(format: "$%.2f", engine.usd)
        let jpy = "≈¥\(Int((engine.usd * EngineProcess.jpyPerUSD).rounded()))"
        let est = engine.running && engine.costIsEstimate ? " " + L10n.t("est.") : ""
        return "\(time) · \(usd) · \(jpy)\(est)"
    }

    private var costTooltip: String {
        costDetail(now: Date()) + "\n" + silenceTooltip
    }

    private var silenceTooltip: String {
        let i = engine.gatedS["in"] ?? 0, o = engine.gatedS["out"] ?? 0
        let saved = (i + o) * 0.0000875
        var s = L10n.f("Silence skipped (not sent): IN %.0f s · OUT %.0f s, about $%.3f saved", i, o, saved)
        if engine.costIsEstimate {
            s += prefs.usesOpenAI
                ? "\n" + L10n.t("Estimate: OpenAI bills $0.034 per minute of audio sent and reports no usage.")
                : "\n" + L10n.t("Estimate from audio seconds until the engine reports token usage.")
        }
        if engine.model != nil {
            s += "\n\n" + (engine.engineChip.map { L10n.f("Engine: %@", $0) + "\n" } ?? "") + engine.engineTooltip
        }
        return s
    }

    /// One symbol per direction, nothing else: ↓ from Meet, ↑ from you, coloured by state
    /// (green live, amber connecting or retrying, grey closed). Words and the delay are in the tooltip.
    private func stream(_ name: String, _ state: SessionState, _ latency: Double?) -> some View {
        let word: String
        let color: Color
        switch state {
        case .connected: word = L10n.t("live"); color = Theme.ok
        case .connecting: word = "…"; color = Theme.accent
        case .reconnecting: word = L10n.t("retry"); color = Theme.accent
        case .closed: word = L10n.t("closed"); color = Theme.streamOff
        case .none: word = engine.running ? "–" : L10n.t("closed"); color = Theme.streamOff
        }
        let lat = latency.map { String(format: " · %.1f s", $0 / 1000) } ?? ""
        let label = "\(name) \(word)\(lat)"   // "IN live · 1.2 s"; the words are localized above
        let tip = label + "\n" + latencyTooltip(name.lowercased())
        return Text(verbatim: name == "IN" ? "↓" : "↑")
            .font(Theme.ui(14, 600))
            .foregroundStyle(color)
            .frame(width: 14)
            .help(tip)
            .accessibilityLabel(Text(verbatim: label))
    }

    private func latencyTooltip(_ dir: String) -> String {
        var lines = [L10n.f("%@ session. The number is the median delay from speech onset to translated audio.", dir.uppercased())]
        if let (o2a, s2d) = engine.lastUtterance[dir] {
            let f = { (v: Double?) in v.map { String(format: "%.1f s", $0 / 1000) } ?? "–" }
            lines.append(L10n.f("Last utterance: onset→audio %@, text→translation %@", f(o2a), f(s2d)))
        }
        return lines.joined(separator: "\n")
    }
}

/// One utterance: arrow, original (grey), translation (strong). Japanese uses Noto Sans JP.
struct TranscriptRowView: View {
    let row: TranscriptRow
    var lang = L10n.lang   // re-renders the tooltips when the UI language changes

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(row.dir == .inbound ? "↓" : "↑")
                .font(Theme.ui(13))
                .foregroundStyle(row.dir == .inbound ? Theme.text4 : Theme.accent)
                .frame(width: 14, alignment: .leading)
                .help(row.dir == .inbound ? (Prefs.shared.isRoom ? L10n.t("From the room") : L10n.t("From Meet")) : L10n.t("From you"))
            Text(row.src.isEmpty ? "…" : row.src)
                .font(Theme.text(row.src, size: 13))
                .foregroundStyle(Theme.text3)
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if row.pending {
                    TypingDots().frame(maxWidth: .infinity, alignment: .leading)
                } else if row.dst.isEmpty {  // settled: the model gave no translation
                    Text(verbatim: "—")
                        .font(Theme.ui(13))
                        .foregroundStyle(Theme.text4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(L10n.t("No translation"))
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.dst)
                            .font(Theme.text(row.dst, size: 14))
                            .foregroundStyle(Theme.textStrong)
                            .lineSpacing(2)
                        if let check = row.check { CheckNote(check: check) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The translation check's note under a translation: the source said a different number or
/// polarity. Panel only; the mini bar captions leave it out on purpose (stability).
struct CheckNote: View {
    let check: RowCheck
    var lang = L10n.lang   // re-renders when the UI language changes

    var body: some View {
        let text = Self.text(check)
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 10, weight: .semibold))
            Text(text)
                .font(Theme.text(text, size: 11))
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Theme.noteAmber)
        .help(L10n.t("kana checked the numbers and negatives in this row against what was heard. The audio was not changed."))
    }

    static func text(_ c: RowCheck) -> String {
        if c.kind == "negation" {
            return c.expect == "affirmative" ? L10n.t("Source is affirmative") : L10n.t("Source is negative")
        }
        return L10n.f("Source says %@ (%@)", c.src, c.expect)
    }
}

/// Where the header mark sits, so the intro mark can land on it.
struct HeaderMarkKey: PreferenceKey {
    static let defaultValue = CGRect(x: 20, y: 26, width: 24, height: 24)
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

private extension Date {
    var dispatchTime: DispatchTime { .now() + max(0, timeIntervalSinceNow) }
}

/// Fixed intro time for offscreen rendering (`kana --render-intro`); nil = live clock.
private struct KanaIntroTimeKey: EnvironmentKey { static let defaultValue: Double? = nil }
extension EnvironmentValues {
    var kanaIntroTime: Double? {
        get { self[KanaIntroTimeKey.self] }
        set { self[KanaIntroTimeKey.self] = newValue }
    }
}
