import AppKit
import AVFoundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// `kana --render-intro <dir>`: renders the opening intro, the panel, the minimized bar and the
/// panel → bar transition to PNG frames (plus GIFs and contact sheets) without opening any
/// window. Views are drawn by an NSHostingView that is never put in a window. `--lang ja` (or
/// KANA_LANG=ja) renders the Japanese UI.
@MainActor
enum IntroRender {
    static let scale: CGFloat = 2

    static func run(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        EngineProcess.previewMode = true
        let prefs = Prefs.shared
        let actions = AppActions(prefs: prefs)
        let hotkey = Hotkey(prefs: prefs, isTalking: { false }, setTalk: { _ in })

        func panel(_ engine: EngineProcess, t: Double?) -> some View {
            PanelView()
                .environmentObject(engine)
                .environmentObject(hotkey)
                .environmentObject(prefs)
                .environmentObject(actions)
                .environment(\.kanaIntroTime, t)
        }

        // 1. Intro: idle panel, 0 → 0.95 s every 50 ms, at the window height of that instant.
        let idle = EngineProcess(prefs: prefs)
        idle.loadPreview(rows: [], running: false, live: false)
        var introFrames: [CGImage] = []
        var t = 0.0
        while t <= PanelView.introLength + 0.051 {
            let h = PanelView.introHeight(t)
            if let img = image(panel(idle, t: t), size: CGSize(width: PanelView.size.width, height: h)) {
                let framed = onCanvas(img, canvas: CGSize(width: 480, height: 760), at: CGPoint(x: 20, y: 20))
                introFrames.append(framed)
                write(framed, dir.appendingPathComponent(String(format: "intro-%04d.png", Int((t * 1000).rounded()))))
            }
            t += 0.05
        }
        writeGIF(introFrames, delay: 0.05, last: 1.2, to: dir.appendingPathComponent("intro.gif"))
        writeSheet(stride(from: 0, to: introFrames.count, by: 2).map { introFrames[$0] }, cols: 5,
                   to: dir.appendingPathComponent("intro-frames.png"))

        // 2. Panel stills: idle, live with a transcript, fake engine.
        let live = EngineProcess(prefs: prefs)
        live.loadPreview(rows: demoRows, running: true, live: true)
        let fake = EngineProcess(prefs: prefs)
        fake.loadPreview(rows: [], running: false, live: false,
                         inputs: [AudioDevice(index: 0, name: "Fake Mic 1"), AudioDevice(index: 1, name: "Fake Mic 2")],
                         outputs: [AudioDevice(index: 2, name: "Fake Speaker 1")], fake: true)
        let full = PanelView.size
        let panelLive = image(panel(live, t: nil), size: full)
        for (name, e) in [("panel-idle", idle), ("panel-fake", fake)] {
            if let img = image(panel(e, t: nil), size: full) { write(img, dir.appendingPathComponent("\(name).png")) }
        }
        if let panelLive { write(panelLive, dir.appendingPathComponent("panel-live.png")) }

        // 3. Minimized bar: idle, live with two lines, talking.
        let barSize = MiniBarController.size
        func bar(_ e: EngineProcess) -> some View {
            MiniBarView(onExpand: {}, onClose: {}).environmentObject(e).environmentObject(BarHover())
                .environmentObject(prefs)
        }
        let talking = EngineProcess(prefs: prefs)
        talking.loadPreview(rows: demoRows, running: true, live: true, talking: true)
        var barLive: CGImage?
        for (name, e) in [("bar-idle", idle), ("bar-live", live), ("bar-talking", talking)] {
            if let img = image(bar(e), size: barSize) {
                write(onCanvas(img, canvas: CGSize(width: barSize.width + 40, height: barSize.height + 40), at: CGPoint(x: 20, y: 20)),
                      dir.appendingPathComponent("\(name).png"))
                if name == "bar-live" { barLive = img }
            }
        }
        // A new line arriving: before and after.
        let before = EngineProcess(prefs: prefs)
        before.loadPreview(rows: Array(demoRows.prefix(3)), running: true, live: true)
        if let a = image(bar(before), size: barSize), let b = barLive {
            writeSheet([a, b], cols: 1, to: dir.appendingPathComponent("bar-new-line.png"))
        }

        // 4. Panel → bar collapse, with the same geometry as PanelBarTransition: the panel
        // snapshot is cropped from the top inside a frame that eases to the bar's frame and
        // fades out over the bar background; radius 18 → 14; 350 ms, cubic-bezier(.6,0,.3,1).
        if let snap = panelLive, let barImg = barLive {
            var frames: [CGImage] = []
            let steps = 14
            for i in 0...steps {
                let p = CubicBezier.trace(Double(i) / Double(steps))
                frames.append(collapseFrame(panel: snap, bar: barImg, p: p, showBar: i == steps))
            }
            frames.append(contentsOf: frames.reversed())     // expand is the reverse
            writeGIF(frames, delay: 0.025, last: 0.8, to: dir.appendingPathComponent("minimize-transition.gif"))
            writeSheet(stride(from: 0, through: steps, by: 2).map { frames[$0] }, cols: 4,
                       to: dir.appendingPathComponent("minimize-frames.png"))
        }
        print("rendered to \(dir.path)")
    }

    static let demoRows: [TranscriptRow] = [
        TranscriptRow(dir: .inbound, src: "こんにちは、聞こえますか？", dst: "Hello, can you hear me?"),
        TranscriptRow(dir: .outbound, src: "Yes, loud and clear.", dst: "はい、よく聞こえます。"),
        TranscriptRow(dir: .inbound, src: "今日は新しいカタログの件で相談したいです。", dst: "I'd like to talk about the new catalogue today."),
        TranscriptRow(dir: .inbound, src: "まず価格表から始めましょう。", dst: "Let's start with the price list."),
    ]

    // MARK: Drawing

    /// Draws a SwiftUI view with an NSHostingView that is never put in a window.
    static func image<V: View>(_ view: V, size: CGSize) -> CGImage? {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
        host.frame = CGRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: .darkAqua)
        host.layoutSubtreeIfNeeded()
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                         pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep.cgImage
    }

    private static func context(_ size: CGSize) -> CGContext {
        let c = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8,
                          bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.scaleBy(x: scale, y: scale)
        c.setFillColor(Theme.ns(0x070708).cgColor)
        c.fill(CGRect(origin: .zero, size: size))
        return c
    }

    /// Places an image (top-left at `at`, y down) on a page-coloured canvas.
    static func onCanvas(_ img: CGImage, canvas: CGSize, at: CGPoint) -> CGImage {
        let c = context(canvas)
        let w = CGFloat(img.width) / scale, h = CGFloat(img.height) / scale
        c.draw(img, in: CGRect(x: at.x, y: canvas.height - at.y - h, width: w, height: h))
        return c.makeImage()!
    }

    /// One collapse frame at progress p (0 = panel, 1 = bar).
    static func collapseFrame(panel: CGImage, bar: CGImage, p: Double, showBar: Bool) -> CGImage {
        let canvas = CGSize(width: max(480, MiniBarController.size.width + 40), height: 760)   // the bar is wider than the panel
        let c = context(canvas)
        let from = CGRect(x: 20, y: 20, width: 440, height: 720)            // y down
        let to = CGRect(x: 20, y: 20, width: MiniBarController.size.width, height: MiniBarController.size.height)
        func lerp(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * CGFloat(p) }
        let r = CGRect(x: lerp(from.minX, to.minX), y: lerp(from.minY, to.minY),
                       width: lerp(from.width, to.width), height: lerp(from.height, to.height))
        let flipped = CGRect(x: r.minX, y: canvas.height - r.maxY, width: r.width, height: r.height)
        let radius = lerp(18, 14)
        let path = CGPath(roundedRect: flipped, cornerWidth: radius, cornerHeight: radius, transform: nil)
        c.saveGState()
        c.addPath(path); c.setFillColor(Theme.ns(0x0E0E10).cgColor); c.fillPath()
        c.addPath(path); c.clip()
        c.setAlpha(CGFloat(1 - p))
        let pw = CGFloat(panel.width) / scale, ph = CGFloat(panel.height) / scale
        c.draw(panel, in: CGRect(x: flipped.minX, y: flipped.maxY - ph, width: pw, height: ph))   // top-left crop
        c.restoreGState()
        c.addPath(path); c.setStrokeColor(Theme.ns(0x26262A).cgColor); c.setLineWidth(1); c.strokePath()
        if showBar {
            c.draw(bar, in: CGRect(x: to.minX, y: canvas.height - to.maxY, width: to.width, height: to.height))
        }
        return c.makeImage()!
    }

    // MARK: Output

    static func write(_ img: CGImage, _ url: URL) {
        try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: url)
    }

    static func writeGIF(_ frames: [CGImage], delay: Double, last: Double, to url: URL) {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames.count, nil) else { return }
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for (i, f) in frames.enumerated() {
            let d = i == frames.count - 1 ? last : delay
            CGImageDestinationAddImage(dest, f, [kCGImagePropertyGIFDictionary:
                [kCGImagePropertyGIFDelayTime: d, kCGImagePropertyGIFUnclampedDelayTime: d]] as CFDictionary)
        }
        CGImageDestinationFinalize(dest)
    }

    static func writeSheet(_ frames: [CGImage], cols: Int, to url: URL) {
        guard let first = frames.first else { return }
        let w = CGFloat(first.width) / scale / 2, h = CGFloat(first.height) / scale / 2, gap: CGFloat = 12
        let rows = (frames.count + cols - 1) / cols
        let size = CGSize(width: CGFloat(cols) * w + CGFloat(cols + 1) * gap, height: CGFloat(rows) * h + CGFloat(rows + 1) * gap)
        let c = context(size)
        for (i, f) in frames.enumerated() {
            let col = CGFloat(i % cols), row = CGFloat(i / cols)
            c.draw(f, in: CGRect(x: gap + col * (w + gap), y: size.height - gap - h - row * (h + gap), width: w, height: h))
        }
        write(c.makeImage()!, url)
    }
}

/// `kana --render-minibar <dir>`: the mini bar (the caption surface while minimized) idle, live
/// with captions, talking, plus a hover still and a long-caption still, drawn offscreen like
/// IntroRender (no window). `--lang ja` (or KANA_LANG=ja) renders the Japanese UI with Japanese
/// captions (English heard, Japanese shown).
@MainActor
enum MiniBarRender {
    static func run(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        EngineProcess.previewMode = true
        let prefs = Prefs.shared
        let ja = L10n.isJapanese
        let rows = ja ? jaRows : IntroRender.demoRows
        let long = ja ? jaLong : enLong
        func engine(_ rows: [TranscriptRow], running: Bool, talking: Bool = false) -> EngineProcess {
            let e = EngineProcess(prefs: prefs)
            e.loadPreview(rows: rows, running: running, live: running, talking: talking)
            return e
        }
        let states: [(String, EngineProcess, Bool)] = [
            ("minibar-idle", engine([], running: false), false),
            ("minibar-live", engine(rows, running: true), false),
            ("minibar-talking", engine(rows, running: true, talking: true), false),
            ("minibar-hover", engine(rows, running: true), true),
            ("minibar-long", engine(rows + [long], running: true), false),
        ]
        let size = MiniBarController.size
        for (name, e, hovering) in states {
            let hover = BarHover()
            hover.inside = hovering
            let view = MiniBarView(onExpand: {}, onClose: {})
                .environmentObject(e).environmentObject(hover).environmentObject(prefs)
            if let img = IntroRender.image(view, size: size) {
                let framed = IntroRender.onCanvas(img, canvas: CGSize(width: size.width + 40, height: size.height + 40),
                                                  at: CGPoint(x: 20, y: 20))
                IntroRender.write(framed, dir.appendingPathComponent("\(name).png"))
            }
        }
        print("rendered to \(dir.path)")
    }

    static let jaRows: [TranscriptRow] = [
        TranscriptRow(dir: .inbound, src: "Hello, can you hear me?", dst: "こんにちは、聞こえますか？"),
        TranscriptRow(dir: .outbound, src: "はい、よく聞こえます。", dst: "Yes, loud and clear."),
        TranscriptRow(dir: .inbound, src: "I'd like to talk about the new catalogue today.", dst: "今日は新しいカタログについてご相談したいです。"),
        TranscriptRow(dir: .inbound, src: "Let's start with the price list.", dst: "まず価格表から始めましょう。"),
    ]
    static let enLong = TranscriptRow(dir: .inbound, src: "来月から新しい価格表を使いますが、既存のお客様には三月末まで今の価格を適用する予定です。",
                                      dst: "We will use the new price list from next month, but existing customers keep the current prices until the end of March.")
    static let jaLong = TranscriptRow(dir: .inbound, src: "We will use the new price list from next month, but existing customers keep the current prices until the end of March.",
                                      dst: "来月から新しい価格表を使いますが、既存のお客様には三月末まで今の価格を適用する予定です。")
}

/// `kana --render-mode <dir>`: the Online / In person switch (docs/superpowers/specs/
/// 2026-11-19-room-mode.md), drawn offscreen like IntroRender: the panel Online, In person, one
/// frame halfway through the switch, the mini bar In person, and (for checking, not in docs)
/// a live In person panel and Setup In person. Files are mode-*.png, with a -ja suffix under
/// `--lang ja`. The mode is set without saving it, and the panel's device choices come from a
/// scratch defaults domain, so the stills never show this Mac's devices or change its settings.
@MainActor
enum ModeRender {
    static func run(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        EngineProcess.previewMode = true
        Prefs.ephemeral = true
        let prefs = Prefs.shared
        let saved = prefs.mode
        defer { prefs.mode = saved }
        let suite = "kana-render-mode"
        let store = UserDefaults(suiteName: suite) ?? .standard
        store.removePersistentDomain(forName: suite)
        defer { store.removePersistentDomain(forName: suite) }
        let actions = AppActions(prefs: prefs)
        let hotkey = Hotkey(prefs: prefs, isTalking: { false }, setTalk: { _ in })
        let sfx = L10n.isJapanese ? "-ja" : ""
        let rows = L10n.isJapanese ? MiniBarRender.jaRows : IntroRender.demoRows

        func panel(_ engine: EngineProcess, p: Double) -> some View {
            PanelView()
                .environmentObject(engine)
                .environmentObject(hotkey)
                .environmentObject(prefs)
                .environmentObject(actions)
                .environment(\.kanaModeProgress, p)
                .defaultAppStorage(store)
        }
        func write(_ img: CGImage?, _ name: String) {
            guard let img else { return }
            IntroRender.write(img, dir.appendingPathComponent("\(name)\(sfx).png"))
            // The header strip on its own, for checking alignment at full resolution.
            if name.hasPrefix("mode-") && !name.contains("minibar") && !name.contains("setup"),
               let strip = img.cropping(to: CGRect(x: 0, y: 0, width: img.width, height: Int(60 * IntroRender.scale))) {
                IntroRender.write(strip, dir.appendingPathComponent("check-header-\(name.dropFirst(5))\(sfx).png"))
            }
        }

        let idle = EngineProcess(prefs: prefs)
        idle.loadPreview(rows: [], running: false, live: false)
        // The transition frame: Online → In person, 40 % of the way (the panel below has
        // already swapped; the knob is mid-turn and the outgoing label is still fading).
        for (name, p) in [("mode-online", 0.0), ("mode-transition", 0.4), ("mode-inperson", 1.0)] {
            prefs.mode = p > 0 ? "room" : "meeting"
            write(IntroRender.image(panel(idle, p: p), size: PanelView.size), name)
        }

        prefs.mode = "room"
        let live = EngineProcess(prefs: prefs)
        live.loadPreview(rows: rows, running: true, live: true, roomState: "listening")
        write(IntroRender.image(panel(live, p: 1), size: PanelView.size), "mode-inperson-live")
        let speaking = EngineProcess(prefs: prefs)
        speaking.loadPreview(rows: rows, running: true, live: true, talking: true, roomState: "speaking")
        write(IntroRender.image(panel(speaking, p: 1), size: PanelView.size), "mode-inperson-speaking")

        let size = MiniBarController.size
        let hover = BarHover()
        let bar = MiniBarView(onExpand: {}, onClose: {})
            .environmentObject(live).environmentObject(hover).environmentObject(prefs)
            .environment(\.kanaModeProgress, 1)
        if let img = IntroRender.image(bar, size: size) {
            write(IntroRender.onCanvas(img, canvas: CGSize(width: size.width + 40, height: size.height + 40),
                                       at: CGPoint(x: 20, y: 20)), "mode-minibar-inperson")
        }

        let model = SetupModel()
        model.loadPreview(devices: [], key: .keychain, mic: .authorized, install: .idle)
        let setup = SetupView(model: model) {}
            .environmentObject(hotkey)
            .environmentObject(idle)
            .environmentObject(actions)
            .environmentObject(prefs)
            .padding(20)
            .frame(width: PanelView.size.width, height: PanelView.size.height, alignment: .top)
            .background(RoundedRectangle(cornerRadius: 18).fill(Theme.bg))
            .foregroundStyle(Theme.text)
            .font(Theme.ui(13))
        write(IntroRender.image(setup, size: PanelView.size), "mode-setup-inperson")
        print("rendered to \(dir.path)")
    }
}

/// `kana --render-check <dir>`: the translation check and the meeting-devices warning
/// (docs/superpowers/specs/2026-11-30-translation-check-and-meet-devices.md), drawn offscreen like
/// ModeRender: check-note.png (a live panel whose transcript holds a magnitude note and a
/// negation note) and meet-devices.png (a live panel with the warning card), -ja under
/// `--lang ja`. Online is set without saving it, the panel's choices come from a scratch defaults
/// domain, and the warning names fake devices, so the stills never show this Mac's devices.
@MainActor
enum CheckRender {
    static func run(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        EngineProcess.previewMode = true
        Prefs.ephemeral = true
        let prefs = Prefs.shared
        let saved = prefs.mode
        defer { prefs.mode = saved }
        prefs.mode = "meeting"
        let suite = "kana-render-check"
        let store = UserDefaults(suiteName: suite) ?? .standard
        store.removePersistentDomain(forName: suite)
        defer { store.removePersistentDomain(forName: suite) }
        let actions = AppActions(prefs: prefs)
        let hotkey = Hotkey(prefs: prefs, isTalking: { false }, setTalk: { _ in })
        let ja = L10n.isJapanese
        let sfx = ja ? "-ja" : ""

        func panel(_ engine: EngineProcess) -> some View {
            PanelView()
                .environmentObject(engine)
                .environmentObject(hotkey)
                .environmentObject(prefs)
                .environmentObject(actions)
                .environment(\.kanaModeProgress, 0)
                .defaultAppStorage(store)
        }
        func write(_ img: CGImage?, _ name: String) {
            guard let img else { return }
            IntroRender.write(img, dir.appendingPathComponent("\(name)\(sfx).png"))
        }

        let base = ja ? MiniBarRender.jaRows : IntroRender.demoRows
        let checked = Array(base.prefix(2)) + (ja ? jaCheckRows : checkRows)
        let notes = EngineProcess(prefs: prefs)
        notes.loadPreview(rows: checked, running: true, live: true)
        write(IntroRender.image(panel(notes), size: PanelView.size), "check-note")

        let warned = EngineProcess(prefs: prefs)
        warned.loadPreview(rows: base, running: true, live: true, warning: fakeWarning)
        write(IntroRender.image(panel(warned), size: PanelView.size), "meet-devices")
        print("rendered to \(dir.path)")
    }

    /// Hearing Japanese: a hundred-fold slip on 億 and a negative that came out affirmative.
    static let checkRows: [TranscriptRow] = [
        TranscriptRow(dir: .inbound, src: "来年の売上は3億円を見込んでいます。", dst: "We expect sales of 3 million yen next year.",
                      check: RowCheck(kind: "magnitude", src: "3億円", expect: "300,000,000")),
        TranscriptRow(dir: .inbound, src: "金曜日の打ち合わせには参加できません。", dst: "I can join the meeting on Friday.",
                      check: RowCheck(kind: "negation", src: "参加できません", expect: "negative")),
    ]
    /// Hearing English (Japanese UI): the same two slips the other way round.
    static let jaCheckRows: [TranscriptRow] = [
        TranscriptRow(dir: .inbound, src: "We expect sales of three hundred million yen next year.", dst: "来年の売上は300万円を見込んでいます。",
                      check: RowCheck(kind: "magnitude", src: "three hundred million yen", expect: "3億")),
        TranscriptRow(dir: .inbound, src: "I can't join the meeting on Friday.", dst: "金曜日の打ち合わせに参加できます。",
                      check: RowCheck(kind: "negation", src: "can't join", expect: "negative")),
    ]
    /// Device names are test data, never this Mac's.
    static let fakeWarning = EngineWarning(kind: "meet_devices", text: "", lang: "ja",
                                           meetMic: "Fake Meet mic", meetSpk: "Fake Meet speaker",
                                           inboundSilent: true)
}

/// `kana --render-setup <dir>`: the Setup page in its first-launch states, drawn offscreen like
/// IntroRender (no window). Device, key and permission states are stubbed; Accessibility shows
/// this process's real state. `--lang ja` (or KANA_LANG=ja) renders the Japanese UI.
@MainActor
enum SetupRender {
    static func run(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        EngineProcess.previewMode = true
        let prefs = Prefs.shared
        let actions = AppActions(prefs: prefs)
        let hotkey = Hotkey(prefs: prefs, isTalking: { false }, setTalk: { _ in })
        let engine = EngineProcess(prefs: prefs)
        engine.loadPreview(rows: [], running: false, live: false)
        let both = [CADevice(id: 1, name: "BlackHole 2ch", inputChannels: 2, outputChannels: 2),
                    CADevice(id: 2, name: "BlackHole 16ch", inputChannels: 16, outputChannels: 16)]
        let states: [(String, [CADevice], KeySource, AVAuthorizationStatus, SetupModel.InstallState)] = [
            ("setup-1-fresh", [], .missing, .notDetermined, .idle),
            ("setup-2-installing", [], .missing, .notDetermined, .working(L10n.t("Waiting for your password…"))),
            ("setup-3-restart", [], .missing, .notDetermined, .needsRestart),
            ("setup-4-key", both, .missing, .notDetermined, .done(L10n.t("Installed. No restart needed."))),
            ("setup-5-ready", both, .keychain, .authorized, .idle),
        ]
        for (name, devices, key, mic, install) in states {
            let model = SetupModel()
            model.loadPreview(devices: devices, key: key, mic: mic, install: install)
            let view = SetupView(model: model) {}
                .environmentObject(hotkey)
                .environmentObject(engine)
                .environmentObject(actions)
                .environmentObject(prefs)
                .padding(20)
                .frame(width: PanelView.size.width, height: PanelView.size.height, alignment: .top)
                .background(RoundedRectangle(cornerRadius: 18).fill(Theme.bg))
                .foregroundStyle(Theme.text)
                .font(Theme.ui(13))
            if let img = IntroRender.image(view, size: PanelView.size) {
                IntroRender.write(img, dir.appendingPathComponent("\(name).png"))
            }
        }
        print("rendered to \(dir.path)")
    }
}
