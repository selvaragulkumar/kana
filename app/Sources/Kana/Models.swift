import Foundation

/// An audio device as reported by `--list-devices --json`.
struct AudioDevice: Identifiable, Hashable, Decodable {
    let index: Int
    let name: String
    var id: String { "\(index):\(name)" }
}

struct DeviceList: Decodable {
    let inputs: [AudioDevice]
    let outputs: [AudioDevice]
    /// Set by app/fake_engine.py: the names are test data, not this Mac's devices.
    let fake: Bool?
}

/// One row: what was heard (source) and what the model said for it (translation).
struct TranscriptRow: Identifiable, Equatable {
    let id = UUID()
    let dir: Direction
    var src: String
    var dst: String
    /// Last time either side changed; the pending-translation give-up timer counts from here.
    var updatedAt = Date()
    /// The engine's row number in this direction (`row` on transcript events); the engine pairs.
    var key: Int? = nil
    /// No translation is coming: the engine said `untranslated`, or the backstop gave up
    /// (`EngineProcess.settleStaleRows`). Shown as a quiet dash instead of typing dots.
    /// A translation that still arrives is shown as usual.
    var settled = false
    /// The engine's translation check found a number or a negative that differs from what was
    /// heard (`check` event). Shown as a note under the translation; the audio is unchanged.
    var check: RowCheck? = nil

    /// Waiting for a translation that may still come.
    var pending: Bool { dst.isEmpty && !settled }
}

/// One `check` event's finding for a row (docs/superpowers/specs/2026-11-30-translation-check-and-meet-devices.md).
struct RowCheck: Equatable {
    /// "number" | "magnitude" | "negation" (another kind from a newer engine is shown like a number).
    let kind: String
    /// The source fragment that triggered it, as heard.
    let src: String
    /// How the source reads in the translation's language: "300,000,000", "tens of billions",
    /// or "negative" / "affirmative" for a negation.
    let expect: String
}

/// A non-fatal `warn` event, shown as a card above the transcript until dismissed or Stop.
struct EngineWarning: Equatable {
    let kind: String
    /// English text from the engine, for kinds this app does not know.
    let text: String
    let lang: String?
    let meetMic: String?
    let meetSpk: String?
    let inboundSilent: Bool?
}

enum Direction: String {
    case inbound = "in"
    case outbound = "out"

    var glyph: String { self == .inbound ? "arrow.down" : "arrow.up" }
    var label: String { self == .inbound ? "IN" : "OUT" }
}

/// One decoded engine event. Unknown fields are ignored; unknown events decode with `ev` only.
struct EngineEvent: Decodable {
    let ev: String
    let t: Double?
    // talk
    let on: Bool?
    // transcript / session / audio
    let dir: String?
    let kind: String?
    let text: String?
    let final: Bool?
    let row: Int?             // transcript: the engine's row in this direction
    let row_text: String?     // transcript: that side of the row after this event
    let merge_into: Int?      // transcript: row `row` was folded into this row
    let state: String?
    let detail: String?
    let sent_s: Double?
    let recv_s: Double?
    let gated_s: Double?
    let usd: Double?          // audio tick / usage: engine-computed cost from server-reported tokens
    let est: Bool?            // audio tick / usage: usd is priced from audio sent (OpenAI), not server counts
    let latency_ms: Double?
    // latency (per utterance)
    let onset_to_audio_ms: Double?
    let src_final_to_dst_final_ms: Double?
    // saved
    let md: String?
    let srt: String?
    // error
    let fatal: Bool?
    // ready
    let model: String?
    let in_model: String?
    let out_model: String?
    let register: String?
    let in_lang: String?
    let out_lang: String?
    let mode: String?         // ready: "meeting" | "room" | "passthrough" (absent from an older engine)
    // check (`kind` above: number | magnitude | negation; `row` and `dir` name the row)
    let src: String?
    let dst: String?
    let expect: String?
    // warn (`kind` above: meet_devices; `text` the engine's English)
    let lang: String?
    let meet_mic: String?
    let meet_spk: String?
    let inbound_silent: Bool?
    // room: "state" above carries "listening" | "speaking" | "settling"
}

/// Session state per direction, shown as a tiny label in the footer.
enum SessionState: String {
    case none = "–"
    case connecting = "connecting"
    case connected = "connected"
    case reconnecting = "reconnecting"
    case closed = "closed"

    /// In sentences and tooltips ("IN session reconnecting: …").
    var spoken: String {
        switch self {
        case .none: return "–"
        case .connecting: return L10n.t("connecting")
        case .connected: return L10n.t("connected")
        case .reconnecting: return L10n.t("reconnecting")
        case .closed: return L10n.t("closed")
        }
    }

    /// Compact form for the footer.
    var short: String {
        switch self {
        case .none: return "–"
        case .connecting: return "…"
        case .connected: return "live"
        case .reconnecting: return "retry"
        case .closed: return "off"
        }
    }
}
