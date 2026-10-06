import Foundation
import Observation
import OdysseusKit
import SwiftUI

/// Chat state that lives beside `AppModel` (whose stored properties are in the shared
/// AppModel.swift): composer toggles, admin flags and privileges, and the cross-area
/// hooks other screens use to tell the chat what is open.
@MainActor @Observable
final class ChatState {
    static let shared = ChatState()

    // MARK: Composer toggles

    /// Deep research for the next send only (chat.js:2074-2078 clears it after sending).
    var research = false
    /// Searches the user's documents (RAG). Off unless turned on, like the web's
    /// unchecked #rag-toggle, which posts use_rag=false (chat.js:1918-1921).
    var rag = UserDefaults.standard.bool(forKey: "chat.rag") {
        didSet { UserDefaults.standard.set(rag, forKey: "chat.rag") }
    }
    /// Network drops recovered this turn (chat.js `_AUTO_NUDGE_CAP = 3`).
    @ObservationIgnored var recoveries = 0

    // MARK: Admin feature flags and privileges (app.js:1311-1359, 1494-1516)

    var features: [String: Bool] = [:]
    var privileges: [String: JSONValue] = [:]

    /// Admin flag; missing means the server default (src/settings.py:218-227).
    func feature(_ name: String) -> Bool {
        features[name] ?? (name != "deep_research")
    }

    /// Per-user privilege; missing (single-user, admin) means allowed.
    func may(_ privilege: String) -> Bool {
        privileges[privilege]?.boolValue ?? true
    }

    func loadFlags(_ client: OdysseusClient) async {
        if let f = try? await client.features() { features = f }
        if let s = try? await client.authStatus() { privileges = s.privileges ?? [:] }
    }

    // MARK: Cross-area context (chat.js:1751-1875)

    /// The document open beside the chat; sent as `active_doc_id`, and it puts the
    /// turn in agent mode. The docs package sets and clears it.
    var activeDocID: String?
    /// The email open in the reader; sent as `active_email_*`. The email package sets it.
    var activeEmail: ActiveEmail?

    struct ActiveEmail: Equatable {
        var uid: String
        var folder: String = "INBOX"
        var account: String?
    }

    /// Document events from the chat stream (doc_stream_open/delta, doc_update,
    /// doc_suggestions). The docs package registers here to stream into its editor.
    @ObservationIgnored var onDocEvent: ((DocStreamEvent) -> Void)?
    /// Opens a document by id; until a docs package sets it, chat just shows the Library.
    @ObservationIgnored var openDocument: ((String) -> Void)?
    /// Opens a generated image in the gallery (`edit` false) or the image editor; the
    /// gallery package sets it. Until then chat just shows the Gallery.
    @ObservationIgnored var openImage: ((_ url: String, _ galleryID: String?, _ edit: Bool) -> Void)?
    var themeRequest: ThemeRequest?
    /// Opens a reply draft (ui_control `open_email_reply`); the email package sets it.
    @ObservationIgnored var openEmailReply: ((_ uid: String, _ folder: String, _ mode: String, _ body: String?) -> Void)?
}

extension AppModel {
    var chat: ChatState { .shared }
}

extension ChatState {
    /// A theme change asked for by the agent (ui_control set_theme / create_theme),
    /// applied by the chat view, which holds the ThemeStore.
    enum ThemeRequest: Equatable {
        case select(String)
        case create(String, ThemeColors)
    }
}

/// The Appearance toggles the transcript reads (Settings → Appearance; app.js:2739-2761).
struct ChatLook: Equatable {
    var showThinking = true
    /// Emoji in replies become `:name:` text (app.js:2911-2960).
    var textEmojis = false
    /// `:fire:` → 🔥 in replies; documents keep shortcodes literal (document.js mdToHtml(…, {shortcodes:false})).
    var shortcodes = false

    init() {}

    init(_ vis: (String) -> Bool) {
        showThinking = vis("show-thinking")
        textEmojis = vis("text-emojis")
        shortcodes = !textEmojis
    }
}

extension EnvironmentValues {
    @Entry var chatLook = ChatLook()
}
