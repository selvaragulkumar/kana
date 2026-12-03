import AppKit
import SwiftUI

/// Online | In person, the slider in the panel header (docs/superpowers/specs/2026-11-19-room-mode.md,
/// "The mode switch"): a 112 × 28 pt pill with the label of the current mode in its track and
/// the kana mark as the 22 pt knob. Switching springs the knob across (about 420 ms) and turns
/// it 180° on the way, so In person shows the mark flipped (red bracket top-left). Under Reduce
/// Motion the two poses crossfade in 150 ms. Disabled while a session is live.
struct ModeSwitch: View {
    @EnvironmentObject private var prefs: Prefs
    @EnvironmentObject private var engine: EngineProcess
    @Environment(\.kanaModeProgress) private var fixedProgress
    private let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    static let width: CGFloat = 112
    static let height: CGFloat = 28
    /// The knob's spring: about 420 ms to settle, a touch of overshoot.
    static let spring = Animation.spring(response: 0.42, dampingFraction: 0.72)
    /// Everything else that follows the mode (accent, labels, device rows).
    static var follow: Animation {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .easeInOut(duration: 0.15) : .easeInOut(duration: 0.42)
    }

    var body: some View {
        let room = prefs.isRoom
        let p = fixedProgress ?? (room ? 1 : 0)
        let locked = engine.running
        Button {
            withAnimation(Self.follow) { prefs.mode = room ? "meeting" : "room" }
            engine.modeChanged()
        } label: {
            Group {
                if reduce && fixedProgress == nil {
                    // No slide, no turn: the two finished poses crossfade.
                    ModeSwitchFace(p: p, online: L10n.t("Online"), inPerson: L10n.t("In person"))
                        .id(room)
                        .transition(.opacity)
                } else {
                    ModeSwitchFace(p: p, online: L10n.t("Online"), inPerson: L10n.t("In person"))
                        .animation(Self.spring, value: p)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(locked)
        .opacity(locked ? 0.5 : 1)
        .help(locked ? L10n.t("Stop to switch")
              : (room ? L10n.t("In person: the room microphone, your earphones and the room speaker. Click for Online.")
                 : L10n.t("Online: Meet or Zoom through BlackHole. Click for In person.")))
        .accessibilityLabel(Text(L10n.t("Mode")))
        .accessibilityValue(Text(room ? L10n.t("In person") : L10n.t("Online")))
    }
}

/// The drawn switch at progress p (0 = Online, 1 = In person). Animatable, so the knob's
/// position, its turn, the track colour and the two labels all follow one interpolated value.
struct ModeSwitchFace: View, Animatable {
    var p: Double
    let online: String
    let inPerson: String

    var animatableData: Double {
        get { p }
        set { p = newValue }
    }

    var body: some View {
        let w = ModeSwitch.width, h = ModeSwitch.height
        let knob: CGFloat = 22, inset: CGFloat = 3
        let travel = w - knob - 2 * inset
        let q = min(max(p, 0), 1)   // the spring may overshoot; labels and colour stay in range
        let accent = Theme.chrome(q)
        let knobX = inset + travel * CGFloat(p) + knob / 2
        // Each label is centred in the free part of the track on its side of the knob.
        let onlineX = (inset + knob + w - inset) / 2, inPersonX = (inset + w - inset - knob) / 2
        return ZStack(alignment: .topLeading) {
            Capsule().fill(accent.opacity(0.12))
            Capsule().strokeBorder(accent.opacity(0.45), lineWidth: 1)
            // The outgoing label slides ahead of the knob and is gone by halfway; the incoming
            // one follows it in from behind, so the knob never crosses visible text.
            label(online)
                .position(x: onlineX + 14 * CGFloat(q), y: h / 2)
                .opacity(max(0, 1 - 2 * q))
            label(inPerson)
                .position(x: inPersonX - 14 * CGFloat(1 - q), y: h / 2)
                .opacity(max(0, 2 * q - 1))
            ZStack {
                Circle().fill(Theme.bg)
                Circle().strokeBorder(accent.opacity(0.7), lineWidth: 1)
                Canvas { gc, size in
                    var g = gc
                    MarkGeometry.draw(in: &g, size: size.width, frame: .init(), color1: .white, color2: Theme.accent)
                }
                .frame(width: 13, height: 13)
                .rotationEffect(.degrees(180 * p))
            }
            .frame(width: knob, height: knob)
            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
            .position(x: knobX, y: h / 2)
        }
        .frame(width: w, height: h)
    }

    private func label(_ s: String) -> some View {
        Text(s)
            .font(Theme.text(s, size: 11, weight: 600))
            .foregroundStyle(Theme.text2)
            .lineLimit(1)
            .fixedSize()
    }
}

/// The mode's badge on a mark: flipped (turned 180°) at p = 1. The turn follows the caller's
/// animation; under Reduce Motion the two poses crossfade instead.
struct ModeFlip: ViewModifier {
    let p: Double
    private let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    func body(content: Content) -> some View {
        if reduce {
            ZStack {
                content.opacity(1 - p)
                content.rotationEffect(.degrees(180)).opacity(p)
            }
        } else {
            content
                .rotationEffect(.degrees(180 * p))
                .animation(ModeSwitch.spring, value: p)   // turns with the knob
        }
    }
}

extension View {
    func modeFlip(_ p: Double) -> some View { modifier(ModeFlip(p: p)) }

    /// Label swap for the mode (cards, device rows): a short slide-and-fade, a fade under Reduce Motion.
    func modeSwap() -> some View {
        transition(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .opacity
                   : .asymmetric(insertion: .offset(y: 6).combined(with: .opacity),
                                 removal: .offset(y: -6).combined(with: .opacity)))
    }
}

/// Fixed mode progress for offscreen renders (`kana --render-mode`): 0 Online, 1 In person,
/// in between a frame of the switch; nil = follow Prefs.mode.
private struct KanaModeProgressKey: EnvironmentKey { static let defaultValue: Double? = nil }
extension EnvironmentValues {
    var kanaModeProgress: Double? {
        get { self[KanaModeProgressKey.self] }
        set { self[KanaModeProgressKey.self] = newValue }
    }
}
