# Web → native parity

Every user-visible capability of the web UI (`static/`), with the native app's
status on branch `feat/macos-native` (audited at 9a107d7, 2026-10-06). The web
code is the spec; each line cites the web source (`static/js/…:line` unless it
says `index.html`, `login.html` or `app.js`) and, where there is one, the API route.

| Mark | Meaning |
| --- | --- |
| ✅ done | Works natively |
| 🟡 partial | Present but incomplete; the line says what's missing |
| ❌ missing | Not in the native app yet |
| ⏳ in progress | Owned by an agent working now (Library, image editor, sessions-sidebar extras, notifications, shortcuts/onboarding/censor/a11y, menu bar/hotkey/Services, companion, Sparkle, bundle size, supervisor) |

**Percent** = (done + ½ partial) ÷ all items, so in-progress items count as not done.

## Summary

| Area | ✅ | 🟡 | ❌ | ⏳ | Items | Done |
| --- | --: | --: | --: | --: | --: | --: |
| App shell & sign-in | 8 | 0 | 3 | 1 | 12 | 67% |
| Chat | 30 | 2 | 11 | 2 | 45 | 69% |
| Composer | 14 | 1 | 8 | 2 | 25 | 58% |
| Markdown & rendering | 6 | 1 | 4 | 0 | 11 | 59% |
| Sessions & sidebar | 3 | 0 | 0 | 12 | 15 | 20% |
| Search | 4 | 0 | 0 | 0 | 4 | 100% |
| Email | 20 | 1 | 4 | 1 | 26 | 79% |
| Calendar | 9 | 1 | 1 | 0 | 11 | 86% |
| Compare | 9 | 0 | 5 | 0 | 14 | 64% |
| Cookbook | 13 | 0 | 5 | 0 | 18 | 72% |
| Deep Research | 6 | 0 | 1 | 1 | 8 | 75% |
| Gallery | 8 | 0 | 0 | 1 | 9 | 89% |
| Image editor | 0 | 0 | 0 | 14 | 14 | 0% |
| Library & documents | 0 | 0 | 0 | 11 | 11 | 0% |
| Notes | 11 | 0 | 2 | 1 | 14 | 79% |
| Tasks | 10 | 0 | 0 | 1 | 11 | 91% |
| Theme | 8 | 0 | 2 | 0 | 10 | 80% |
| Brain (memory & skills) | 10 | 0 | 1 | 0 | 11 | 91% |
| Settings | 19 | 1 | 3 | 1 | 24 | 81% |
| Notifications & toasts | 1 | 0 | 0 | 3 | 4 | 25% |
| Shortcuts, onboarding, censor, accessibility | 1 | 0 | 0 | 5 | 6 | 17% |
| Native platform | 1 | 0 | 0 | 6 | 7 | 14% |
| **Overall** | **191** | **7** | **50** | **62** | **310** | **63%** |

Overall **63%** done. Leaving out the 62 in-progress items, the areas that nobody owns right now are 78% done (50 missing, 7 partial).

## Top gaps outside the in-progress areas

Five work packages, in suggested order. Each fits one agent and touches one or two areas.

**WP1 · Agent events and research inside chat** (chat, composer, research)
- Handle `research_progress` / `research_findings` / `research_done` in the chat stream: live synapse in the bubble (reuse `Research/SynapseView`), findings box, report button.
- "Chat about this research" from the Research screen, and the composer's deep-research toggle.
- Composer "use my documents" (RAG) toggle (`use_rag`).
- Notices for `skill_saved` / `skill_save_failed`, `teacher_takeover` / `escalation_failed`, `agent_prep`; stalled-stream "Nudge it".
- Missing slash commands: /rag, /event, /prompt, /stats, /shortcuts, /toggle research|doc|sidebar.

**WP2 · Chat media and rich rendering** (chat, markdown)
- Actions on images in chat (copy prompt, download, attach to a new prompt, open in gallery, delete; "edit in editor" once the editor lands) and a full-resolution viewer.
- View / edit the vision OCR text of image attachments; crop an image before sending.
- HTML preview for code blocks, shared with Compare panes.
- Mermaid diagrams, real math typesetting, emoji shortcodes / custom emoji, `<details>` blocks; emoji picker in the composer.
- Chat header: model name and an export menu (today export is only `/export`).

**WP3 · Tool-area long tail** (email, calendar, compare, cookbook, notes)
- Email: chat about an email; open the event an email refers to; HTML body and inline images in the Library reader; thread bubbles; reader tabs.
- Calendar: natural-language quick add (`/api/calendar/quick-parse`); drag to create / move / resize in week and day views; fix the multi-day bar placement (see Visual defects).
- Compare: shuffle-pool editor, per-pane model swap, eval-prompt picker, `[CMP]` session cleanup; fix the selector layout (see Visual defects).
- Cookbook: remote servers (SSH test, key setup, bootstrap, colours), engine rebuild, hardware-fit profiles, kill-pid, endpoint probe.
- Notes: drawing notes; editor draft autosave.

**WP4 · Settings that don't take effect yet, and missing settings** (settings, theme, brain, app shell)
- Apply the Appearance visibility prefs: sidebar items, chat header, full width, welcome text, composer buttons, text-only emojis, show-thinking. They are saved but nothing reads them.
- Password vault (`/api/vault/*`); Codex / Claude plugin downloads.
- Built-in skills: view, edit, revert (`/api/skills/builtin/{name}`).
- Theme: custom local fonts (`/api/fonts/custom`), colour-zone highlight.
- App shell: self-service sign-up, the activity heartbeat that pauses background tasks while the user is active, AI name.

**WP5 · Personas, voices and special chat modes** (chat, settings)
- Persona templates: save / create / delete, "Create Persistent Chat", AI expand.
- Server text-to-speech and speech-to-text: the AI Defaults TTS card (provider, model, voice, speed, preview, clear cache), auto read-aloud toggle, Whisper transcription. Today native uses Apple's on-device voices and recogniser.
- Nobody (incognito) mode, group chat, and the personal assistant with check-ins.

## Visual defects

From the screenshot tour (`scripts/macos/screenshot-tour.sh`, every screen in the dark and light themes, 1200×800). The remaining screens render cleanly in both themes.

1. **Compare, both themes.** The header sits about 32pt lower than on every other screen, with an empty band above it. The model-selector block (the A/B rows, "+ Add Model", Shuffle, Scoreboard) has no horizontal padding: it runs into the sidebar edge and the window's right edge. Large empty gaps sit above and below it.
2. **Calendar month view, both themes.** Multi-day event bars are drawn on the boundary between week rows instead of inside their week. One bar floats over the next row's day numbers, and another is clipped by the bottom edge of the grid.
3. **Standard pop-up menus, mostly visible in dark.** Tasks "Recent", Search "20 results", Settings "LLM" / provider, and the Research pickers use the stock grey macOS pop-up style instead of the design system, so they stand out from the themed controls around them.
4. **Library.** Shows the "Library is being rebuilt natively" placeholder (expected while doc-library is in progress).

The tour has two limits. It cannot reach sub-tabs, sheets or admin-only Settings tabs, because the shared backend runs with auth off and reports `is_admin: false`. It also shows each screen in its empty state, so the shared backend's data decides what is visible (for example, there are no chats in the sidebar).

## Browser-only, no native meaning (n/a)

- Service worker and web manifest (`static/sw.js`, `static/manifest.json`): the app is installed natively.
- Floating, draggable, snapping and tiling tool windows, z-order, resize handles, minimise / restore (`modalManager.js`, `tileManager.js`, `windowDrag.js`, `modalSnap.js`, `toolWindowZOrder.js`, `windowResize.js`): each area is a screen in one window.
- Mobile layout, swipe-to-open sidebar, swipe-to-delete, pull-to-refresh, long-press drag (`sidebar-layout.js`, `sessions.js`, `notes.js`, `emailLibrary.js`).
- The 401 redirect to `/login` and the `fetch` patch (`app.js`): the app shows its own sign-in.
- Favicon tinting (`theme.js` `_updateFavicon`), the theme / settings window-opacity preview, and the startup loader shell (`startupShell.js`).
- Client perf beacons (`/api/client-perf`), `sendBeacon`, and localStorage caches (email prewarm, library caches).
- Web Speech API fallback for voice input (native uses SFSpeechRecognizer).
- Server-side folder browser for the workspace (`/api/workspace/browse`): native uses the system folder picker.
- `memory.js` `extractMemory`: exported but never called by the web UI.

## Checklist

### App shell & sign-in
_Units: supervisor, backend-gaps, chat._

- [x] ✅ Starting screen while the backend boots, with Retry / Show Logs on failure — `startupShell.js:58` · GET /api/auth/status
- [x] ✅ First-run admin account creation — `login.html:472` · POST /api/auth/setup
- [x] ✅ Sign in with username + password — `login.html:428` · POST /api/auth/login
- [x] ✅ Two-factor code at sign-in — `login.html:422` · POST /api/auth/login (totp_code)
- [ ] ❌ Self-service sign-up when open signup is on (login page "Create account") — `login.html:365` · POST /api/auth/signup
- [x] ✅ Sidebar navigation to every area (Search, Email, Tools group, Settings cog) — `index.html:760`
- [x] ✅ Collapse / expand the Tools group — `section-management.js:9`
- [x] ✅ User bar with avatar, name and settings cog — `index.html:961`
- [ ] ❌ Activity heartbeat that pauses background tasks while the user is active — `app.js:142` · POST /api/activity/heartbeat
- [ ] ❌ Rename the assistant (AI name) — `app.js:1579` · POST /api/ai/name
- [ ] ⏳ Deep links that open an area (/notes, /calendar, /email, …) — `app.js:1103` · mac-integration (URL scheme)
- [x] ✅ Single-window app with the area beside the sidebar (web floats tool windows; see n/a)

### Chat
_Unit: chat._

- [x] ✅ Send a message and stream the reply (SSE) — `chat.js:2089` · POST /api/chat_stream
- [x] ✅ Stop generation (only the matching run) — `chat.js:870` · POST /api/chat/stop/{session}
- [x] ✅ Queue messages while a reply streams; send-now / remove queued — `chat.js:995`
- [x] ✅ Leave a chat while it streams and reattach later (resume) — `chat.js:4894` · GET /api/chat/resume/{session}
- [x] ✅ Live "Thinking…" section with timer, collapsed afterwards — `chat.js:2499`
- [x] ✅ Agent tool timeline with running labels and elapsed time — `chat.js:2255`
- [x] ✅ Unified diff for file-editing tools — `chatRenderer.js:451`
- [x] ✅ Browser-tool screenshots inline — `chat.js:3706`
- [x] ✅ Agent questions and tool-approval cards — `chatRenderer.js:2373`
- [x] ✅ Plan mode: plan reply, then Execute with the approved plan — `chat.js:3821`
- [x] ✅ Step-limit / tool-budget notices with Continue — `chat.js:3315`
- [ ] ❌ Stalled-stream detector with "Nudge it" — `chat.js:4765`
- [x] ✅ Web sources box, RAG sources box, memories-used pill — `chat.js:4174`
- [x] ✅ Generated images inline — `chat.js:2876`
- [ ] ❌ Image actions on chat images: copy prompt, download, attach to new prompt, edit in editor, open in gallery, delete — `chatRenderer.js:1478`
- [ ] ❌ Full-resolution image viewer — `chatRenderer.js:256`
- [x] ✅ Footer metrics with details popover (tokens, speed, model) — `chatRenderer.js:1720`
- [x] ✅ Model provenance labels (routed model, fallback) — `chatModelProvenance.js:2`
- [x] ✅ Copy message — `chatRenderer.js:1729`
- [x] ✅ Edit an assistant message in place — `chatRenderer.js:312` · POST /api/session/{id}/edit-message
- [x] ✅ Regenerate from here, with variant paging — `chatRenderer.js:1740`
- [x] ✅ Rewrite shorter / Explain simpler — `chatRenderer.js:1744`
- [x] ✅ Fork conversation from a message — `chatRenderer.js:1752` · POST /api/session/{id}/fork
- [x] ✅ Delete a message pair — `chatRenderer.js:1756` · POST /api/session/{id}/delete-messages
- [x] ✅ Edit & resend / resend a user message — `chatRenderer.js:1955`
- [x] ✅ Continue an interrupted reply — `chat.js:1219`
- [x] ✅ Load earlier messages when scrolling up — `sessions.js:191` · GET /api/history/{session}
- [x] ✅ Context-usage ring, popover and Compact — `chat.js:185` · POST /api/session/{id}/compact
- [x] ✅ Scroll-to-bottom button — `index.html:1300`
- [x] ✅ Empty-chat welcome (logo + "New chat ready") — `chatRenderer.js:1662`
- [ ] 🟡 Read aloud — native uses AVSpeechSynthesizer; the web's server TTS voices/providers (/api/tts/synthesize) are not used — `tts-ai.js:482`
- [ ] ❌ In-chat deep research: research_progress / research_findings / research_done events, live synapse in the bubble, findings box, report button — `chat.js:3089` · GET /api/research/result/{id}
- [ ] ⏳ Document streaming from chat into the editor (doc_stream_open/delta, doc_update, doc_suggestions) — `chat.js:3770` · doc-editor
- [ ] ❌ "Skill saved" / "skill save failed" notices — `chat.js:3941`
- [ ] ❌ Teacher takeover / escalation-failed notices — `chat.js:3918`
- [ ] ❌ Agent prep status line — `chat.js:2881`
- [x] ✅ Workspace-rejected and context-trimmed notices — `chat.js:3229`
- [x] ✅ ui_control events (agent opens panels / flips toggles) — `chatStream.js:3`
- [ ] ❌ Group chat (several models / characters in one chat) — `group.js:439` · /api/presets/groups
- [ ] ❌ Personal assistant chat with scheduled check-ins — `assistant.js:23` · /api/assistant/*
- [ ] ❌ Nobody (incognito) mode: no memory, no saved history — `index.html:987`
- [ ] 🟡 Export transcript (md/json/txt/html) — only via /export; no header export menu or model name above the chat — `app.js:365` · GET /api/session/{id}/export
- [ ] ❌ View / edit the vision OCR text of an image attachment — `chatRenderer.js:168` · /api/upload/{id}/vision
- [x] ✅ Attachment cards on user turns open the file — `chatRenderer.js:87`
- [ ] ⏳ "Import attachments to the document library?" banner — `chat.js:1699` · doc-library

### Composer
_Unit: chat._

- [x] ✅ Multi-line input; Return sends, Shift+Return new line — `chat.js:1106`
- [x] ✅ Slash-command autocomplete, including skills — `slashAutocomplete.js:26` · GET /api/skills/slash-catalog
- [x] ✅ Chat slash commands (/new /rename /fork /truncate /delete /archive /favorite /switch /sort /info /clear /export /attach) — `slashCommands.js:5755`
- [x] ✅ Toggle / tool / memory / utility commands (/web /bash /plan /workspace /memory /note /todo /skills /model(s) /find /compact /usage /sh /mcp /ping /help, panel openers) — `slashCommands.js:5776`
- [ ] ❌ /rag, /event, /prompt, /stats, /shortcuts and /toggle research|doc|sidebar — `slashCommands.js:5825`
- [ ] ⏳ /setup provider wizard and /demo tour — `slashCommands.js:5853` · shortcuts-onboarding
- [x] ✅ ↑ on an empty composer recalls the last prompt — `composerArrowUpRecall.js:2`
- [x] ✅ Attach via picker, drag & drop, and paste — `fileHandler.js:210` · POST /api/upload
- [x] ✅ Attachment strip with remove (collapses to "N files") — `fileHandler.js:220`
- [ ] ❌ Crop an image before sending — `fileHandler.js:58`
- [x] ✅ Model picker: search, favourites, recents, endpoint groups, offline dimming, refresh — `modelPicker.js:201` · GET /api/models
- [x] ✅ Agent / Chat mode switch — `index.html:1200`
- [x] ✅ Web search and shell toggles; plan mode (Tab) — `index.html:1146`
- [x] ✅ Workspace folder pick / clear (native folder picker) — `workspace.js:3` · POST /api/workspace/vet
- [x] ✅ Persona & prompt sheet (character, system prompt, prefix/suffix, temperature, max tokens) — `presets.js:637` · POST /api/presets/custom
- [x] ✅ Load a saved persona — `presets.js:245` · GET /api/presets/templates
- [ ] ❌ Save / create / delete persona templates; "Create Persistent Chat" — `presets.js:484` · /api/presets/templates/{id}
- [ ] ❌ AI expand (notes → full system prompt) — `presets.js:136` · POST /api/presets/expand
- [ ] ❌ Use-my-documents (RAG) toggle in the composer — `index.html:1112` · use_rag
- [ ] ❌ Deep-research toggle in the composer — `index.html:1172`
- [ ] ⏳ Document-editor toggle in the composer — `index.html:1106` · doc-editor
- [ ] ❌ Auto read-aloud toggle — `index.html:1132`
- [ ] 🟡 Voice input — on-device SFSpeechRecognizer; the web's server Whisper transcription (/api/stt/transcribe) is not used — `voiceRecorder.js:9`
- [ ] ❌ Emoji picker — `emojiPicker.js:118`
- [x] ✅ One send button that becomes mic / send / stop / queue — `chat.js:895`

### Markdown & rendering
_Unit: chat._

- [x] ✅ Headings, paragraphs, lists, quotes, tables, rules, links, inline code — `markdown.js:609`
- [x] ✅ Code blocks with language label, highlighting, copy, edit — `codeRunner.js:69`
- [x] ✅ Run Python / Bash code blocks on the server — `codeRunner.js:309` · POST /api/shell/exec
- [x] ✅ Run JavaScript code blocks (JavaScriptCore instead of an iframe) — `codeRunner.js:244`
- [ ] ❌ HTML code-block preview — `codeRunner.js:360`
- [x] ✅ Streaming renderer that only re-lays out the growing tail — `streamingRenderer.js:19`
- [x] ✅ Thinking / reasoning markup normalisation — `markdown.js:581`
- [ ] 🟡 Math — rendered as monospace with common LaTeX mapped to Unicode; no real typesetting (web: KaTeX) — `markdown.js:20`
- [ ] ❌ Mermaid diagrams — `markdown.js:19`
- [ ] ❌ Emoji shortcodes and custom emoji images — `markdown.js:493` · GET /api/emoji/{name}
- [ ] ❌ Collapsible `<details>` blocks — `markdown.js:181`

### Sessions & sidebar
_Unit: sessions (⏳ in progress)._

- [x] ✅ Session list; open a chat — `sessions.js:1669` · GET /api/sessions
- [x] ✅ New chat (button, ⌘N) — `index.html:760`
- [x] ✅ Rename and delete from the context menu — `sessions.js:493` · PUT/DELETE /api/session/{id}
- [ ] ⏳ Favourites section — `sessions.js:1060`
- [ ] ⏳ Date-bucket headers (Today, Yesterday, …) with collapse — `sessions.js:969`
- [ ] ⏳ Folders: move to folder, folder order — `sessions.js:369`
- [ ] ⏳ Sort modes and LLM auto-sort into folders — `app.js:1425` · POST /api/sessions/auto-sort
- [ ] ⏳ Multi-select with bulk archive / delete — `sessions.js:1561` · POST /api/sessions/bulk-delete
- [ ] ⏳ Archived chats: browse, restore, delete — `sessions.js:3557` · GET /api/sessions/archived
- [ ] ⏳ Chats library window (chats / documents / research / archive tabs) — `sessions.js:3182`
- [ ] ⏳ Drag to reorder — `sessions.js:2504`
- [ ] ⏳ Streaming / research / finished dots on rows — `sessions.js:2610`
- [ ] ⏳ Keyboard navigation in the list — `sessions.js:2455`
- [ ] ⏳ Sidebar collapse to icon rail, toggle (Ctrl+B), resize — `sidebar-layout.js:28`
- [ ] ⏳ Reorder sidebar sections by drag — `section-management.js:120`

### Search
_Unit: search._

- [x] ✅ Search every conversation (Ctrl/⌘K) — `search-chat.js:34` · GET /api/search
- [x] ✅ Results grouped by chat with the match highlighted — `search-chat.js:65`
- [x] ✅ Relative timestamps — `search-chat.js:72`
- [x] ✅ ↑↓ to move, Return to open the chat — `search-chat.js:153`

### Email
_Units: email-inbox, email-compose, email-library._

- [x] ✅ Inbox: folder picker and message list — `emailInbox.js:438` · GET /api/email/folders, /api/email/list
- [x] ✅ Unread count — `emailInbox.js:315` · GET /api/email/unread
- [x] ✅ Read an email with sanitised HTML and blocked remote images — `emailInbox.js:58` · GET /api/email/read/{uid}
- [x] ✅ Sender filter, urgency colouring, tags — `emailInbox.js:547`
- [x] ✅ Archive, delete, mark done, remind to reply — `emailInbox.js:1103` · POST /api/email/{action}/{uid}
- [ ] ❌ Chat about this email (opens a chat seeded with it) — `emailInbox.js:1333`
- [ ] ❌ Open the calendar event an email refers to — `emailInbox.js:49`
- [x] ✅ Compose: To/Cc/Bcc with contact autocomplete — `emailLibrary/replyRecipients.js:20` · GET /api/email/contacts, /api/contacts/search
- [x] ✅ Compose: attachments; forward keeps the original's attachments — `emailLibrary.js:6565` · POST /api/email/compose-upload
- [x] ✅ Compose: AI-drafted reply with optional context — `emailLibrary.js:8400` · POST /api/email/ai-reply
- [x] ✅ Compose: signature, quoted text with signature fold — `emailLibrary/signatureFold.js:35`
- [x] ✅ Send, schedule send, cancel scheduled, save draft, discard — `emailLibrary.js:4829` · POST /api/email/send, /api/email/schedule, /api/email/draft
- [x] ✅ Library: account strip, switch and default account — `emailLibrary.js:3196` · GET /api/email/accounts
- [x] ✅ Library: search with pills and suggestions; filter picker — `emailLibrary.js:4102` · GET /api/email/search
- [x] ✅ Library: date-grouped cards, pinned, unread toggle, load more — `emailLibrary.js:4954`
- [x] ✅ Library reader: summary, translate (incl. other language), AI reply chooser — `emailLibrary.js:7415` · POST /api/email/summarize, /api/email/translate
- [x] ✅ Library: more menu (read/unread, spam / not spam, delete, move), bulk actions — `emailLibrary.js:8142`
- [x] ✅ Library: recipient chips (copy, show all from, save to contacts) — `emailLibrary.js:712` · POST /api/contacts/add
- [x] ✅ Library: attachments save / download all as .zip — `emailLibrary.js:6805` · GET /api/email/attachments-download/{uid}
- [x] ✅ Library: unsubscribe and cleanup review — `emailLibrary.js:1555` · POST /api/email/unsubscribe/scan, /execute, /cleanup
- [x] ✅ Library: scheduled view, reminders, notes on emails — `emailLibrary.js:8671`
- [x] ✅ Email settings page: auto-reply, writing style, cleanup — `emailLibrary.js:239` · /api/email/config, /api/email/style
- [ ] 🟡 Library reader body — plain text only; no HTML rendering or inline images (the inbox reader has both) — `emailLibrary.js:5748`
- [ ] ❌ Conversation "bubbles" view of a thread — `emailLibrary.js:6092`
- [ ] ❌ Open emails as separate reader tabs / windows — `emailLibrary.js:7019`
- [ ] ⏳ Open an attachment as a document — `emailLibrary.js:6658` · doc-library

### Calendar
_Units: calendar-views, calendar-events._

- [x] ✅ Day, week, month, year and agenda views; prev / next / today — `calendar.js:822` · GET /api/calendar/events
- [x] ✅ Calendar filter chips (show / hide calendars) — `calendar.js:60`
- [x] ✅ Search all events; selected-day panel — `calendar.js:761`
- [x] ✅ Multi-day events as bars; now-line; zoomable hour height — `calendar.js:1135`
- [x] ✅ Create / edit / delete events: dates, all-day, location, repeat, description, reminder, colour, calendar — `calendar.js:555` · POST/PUT/DELETE /api/calendar/events
- [x] ✅ Event reminders as system notifications — `calendar/reminders.js:106`
- [x] ✅ CalDAV accounts: add, edit, test, remove; sync — `calendar.js:864` · /api/calendar/config/accounts, /api/calendar/test, /api/calendar/sync
- [x] ✅ Calendars: rename, recolour, add, delete — `calendar.js:864`
- [x] ✅ .ics import and export — `calendar.js:840` · /api/calendar/import, /api/calendar/export/{id}
- [ ] 🟡 Week/day grid: click an empty slot to create; no drag to create, move or resize — `calendar.js:1336`
- [ ] ❌ Natural-language quick add ("lunch with Sam Friday 1pm") — `calendar.js:2033` · POST /api/calendar/quick-parse

### Compare
_Units: compare-select, compare-run._

- [x] ✅ Pick 2–8 models (endpoint + model per slot), add / remove slots — `compare/selector.js:60` · GET /api/models
- [x] ✅ Chat / Agent / Research modes; blind mode; parallel or sequential; timeout — `compare/index.js:81`
- [x] ✅ Send one prompt to every pane; stop all or one pane — `compare/index.js:577` · POST /api/chat_stream
- [x] ✅ Re-roll a pane; expand a pane — `compare/panes.js:74`
- [x] ✅ Vote A / B / tie, reveal, score; scoreboard — `compare/vote.js:144` · POST /api/compare/{id}/vote
- [x] ✅ Shuffle models — `compare/panes.js:659`
- [ ] ❌ Shuffle-pool editor — `compare/index.js:1427`
- [x] ✅ Export: copy Markdown, save .md, print — `compare/index.js:1072`
- [x] ✅ Copy one pane's response — `compare/panes.js:258`
- [ ] ❌ HTML preview inside a pane — `compare/panes.js:217`
- [ ] ❌ Swap a pane's model from its header dropdown — `compare/panes.js:544`
- [ ] ❌ Eval-prompt picker (preset benchmark prompts) — `compare/index.js:1221`
- [ ] ❌ Clean up the [CMP] sessions a run created — `compare/index.js:62` · POST /api/sessions/bulk-delete
- [x] ✅ Reset — `compare/panes.js:761`

### Cookbook
_Units: cookbook-browse, cookbook-downloads, cookbook-serve, cookbook-running, cookbook-diagnosis._

- [x] ✅ Detect hardware (cached; rescan), or set it by hand — `cookbook-hwfit.js:838` · GET /api/hwfit/system, /api/hwfit/models
- [x] ✅ Model fit list: search, sort, fit filter, quant / context / speed columns, modes — `cookbook-hwfit.js:529`
- [x] ✅ Trending models that fit — `cookbook.js:2089`
- [x] ✅ Pick the server to scan and serve on — `cookbook.js:264`
- [x] ✅ Direct download from Hugging Face or Ollama; progress, retry, cancel — `cookbookDownload.js:622` · POST /api/model/download
- [x] ✅ Downloaded models list with size and delete; cached adapters — `cookbookDownload.js:526`
- [x] ✅ Serve form: backend detection, flags, GPUs, context, env, HF token, model dir — `cookbook.js:672` · POST /api/tasks (serve task)
- [x] ✅ Port conflicts: launch on next free port / stop & launch — `cookbookServe.js:77`
- [x] ✅ Register a served model as an endpoint — `cookbookServe.js:2565` · POST /api/model-endpoints
- [x] ✅ Serve presets — `cookbook.js:1039`
- [x] ✅ Running tasks: logs, stop, force kill, restart, GPU usage, copy crash report — `cookbookRunning.js:2039` · /api/cookbook/tasks/status, /api/shell/stream
- [x] ✅ Serve diagnosis, dependency recipes and installs — `cookbook-diagnosis.js:71` · /api/cookbook/packages, /api/cookbook/install-system-deps
- [x] ✅ Scheduled serves — `cookbookSchedule.js:121` · /api/tasks (scheduled serve)
- [ ] ❌ Add / edit remote servers: SSH test, SSH-key setup, bootstrap, server colours — `cookbook-hwfit.js:2326` · POST /api/cookbook/test-ssh, /ssh-key, /setup
- [ ] ❌ Rebuild the serving engine — `cookbook.js:1181` · POST /api/cookbook/rebuild-engine
- [ ] ❌ Hardware-fit profiles in the serve form — `cookbookServe.js:1754` · GET /api/hwfit/profiles
- [ ] ❌ Kill the process holding a port — `cookbookServe.js:2829` · POST /api/cookbook/kill-pid
- [ ] ❌ Probe a served endpoint from the running list — `cookbookRunning.js:3815` · POST /api/model-endpoints/{id}/probe

### Deep Research
_Unit: research._

- [x] ✅ Compose a query with rounds, format, search engine, endpoint and model — `research/panel.js:482`
- [x] ✅ Queue or start; start all queued in parallel or sequence — `research/panel.js:830` · POST /api/research/start
- [x] ✅ Live progress over SSE with the synapse graph — `researchSynapse.js:23` · GET /api/research/stream/{id}
- [x] ✅ Cancel, retry, edit, remove jobs; clear all — `research/jobs.js:207`
- [x] ✅ Past research library — `research/panel.js:190` · GET /api/research/library
- [x] ✅ Report view (native, from the saved JSON) and copy as Markdown — `research/panel.js:1097` · GET /api/research/detail/{id}
- [ ] ❌ "Chat about this research" — `research/panel.js:1215`
- [ ] ⏳ Completion notification and rail badge — `research/jobs.js:382` · notifications

### Gallery
_Units: gallery-grid, image-generate._

- [x] ✅ Photos grid with search, tag / source / favourite filters and sort — `gallery.js:1230` · GET /api/gallery/library
- [x] ✅ Upload photos, videos and folders (picker and drop) — `gallery.js:334` · POST /api/gallery/upload
- [x] ✅ Multi-select with bulk delete, tag, add to album — `gallery.js:510`
- [x] ✅ Detail view: prev / next, rotate, metadata, tags, album, open the chat that made it — `gallery.js:1367` · PATCH /api/gallery/{id}, POST /api/gallery/{id}/rotate
- [x] ✅ Favourite, rename, download, delete, Quick Look — `gallery.js:194`
- [x] ✅ AI-tag untagged photos; clear AI tags — `gallery.js:2104`
- [x] ✅ Albums: create, rename, delete, cover, upload into, select-many delete — `gallery.js:490` · /api/gallery/albums
- [x] ✅ Generate images from a prompt (native form; the web does this through chat) — `chat.js:2876` · POST /api/images/generate
- [ ] ⏳ Editor landing and saved editor drafts (resume / delete) — `gallery.js:921` · GET /api/editor-drafts · image-editor

### Image editor
_Units: image-editor, image-editor-ai (⏳ in progress; the native view is still a contract stub)._

- [ ] ⏳ Open a photo in the editor; canvas pan / zoom — `galleryEditor.js:4068`
- [ ] ⏳ Layers panel (add, reorder, opacity, merge) — `editor/layer-panel.js:54`
- [ ] ⏳ Brush, eraser, shapes, text, fill — `editor/stroke-pipeline.js:23`
- [ ] ⏳ Selection tools (marquee, lasso, magic wand) — `editor/wire-selection-controls.js:46`
- [ ] ⏳ Crop, rotate, transforms, snapping — `editor/canvas-transforms.js:21`
- [ ] ⏳ Filters and adjustments — `galleryEditor.js:26`
- [ ] ⏳ History panel with undo / redo — `editor/history-panel.js:25`
- [ ] ⏳ Keyboard shortcuts popover — `editor/shortcuts-popover.js:15`
- [ ] ⏳ Import from clipboard / drop; export — `editor/clipboard-and-drop.js:31`
- [ ] ⏳ Save / resume drafts — `galleryEditor.js:1113` · /api/editor-drafts
- [ ] ⏳ AI inpaint and mask — `editor/ai-inpaint.js:14` · POST /api/image/inpaint, /api/image/mask
- [ ] ⏳ AI remove background, sharpen — `editor/ai-rembg.js:5` · POST /api/image/remove-bg
- [ ] ⏳ AI upscale, harmonize — `editor/ai-tools-misc.js:9` · POST /api/image/upscale-local
- [ ] ⏳ AI denoise, face enhance — `galleryEditor.js:538` · POST /api/image/denoise

### Library & documents
_Units: doc-library, doc-editor, doc-export (⏳ in progress; the native screen is a placeholder)._

- [ ] ⏳ Document library grid with search, sort and tabs (documents, chats, research, archive) — `documentLibrary.js:29` · GET /api/documents/library
- [ ] ⏳ New document; open / rename / archive / delete — `documentLibrary.js:186` · POST /api/document
- [ ] ⏳ Tabbed editor for Markdown, HTML and CSV — `document.js:61`
- [ ] ⏳ AI edit suggestions — `document.js:8244`
- [ ] ⏳ Versions and restore — `document.js:5779` · GET /api/document/{id}/versions
- [ ] ⏳ Export to PDF with preview; render pages — `document.js:621` · /api/document/{id}/export-pdf
- [ ] ⏳ Signatures and AI-filled annotations — `document.js:1234` · /api/signatures
- [ ] ⏳ Import PDF; extract PDF text — `document.js:9565` · POST /api/documents/import-pdf
- [ ] ⏳ Export all as .zip — `documentLibrary.js:1307`
- [ ] ⏳ Tidy / AI tidy the library — `documentLibrary.js:3288`
- [ ] ⏳ Prepare a signed reply to an email — `document.js:9310`

### Notes
_Unit: notes._

- [x] ✅ Masonry grid and list view of note cards — `notes.js:1994` · GET /api/notes
- [x] ✅ Quick add: note / to-do / image — `notes.js:2098` · POST /api/notes
- [x] ✅ Editor: note, to-do and goal types; checklist rows with indent and reorder — `notes.js:3827`
- [x] ✅ Colours and background images — `notes.js:350`
- [x] ✅ Tags, pin, archive with undo, delete — `notes.js:406` · PUT /api/notes/{id}
- [x] ✅ Search and filter chips (Today, Goals, Reminders, #tags) — `notes.js:1528`
- [x] ✅ Multi-select with bulk actions — `notes.js:1456`
- [x] ✅ Drag to reorder cards — `notes.js:5276`
- [x] ✅ Copy a note; links are clickable — `notes.js:4622`
- [x] ✅ Ask the agent to solve a note or a to-do item — `notes.js:4487`
- [x] ✅ Reminders with presets and repeat rules, delivered as system notifications — `notes.js:969`
- [ ] ❌ Drawing notes (sketch canvas saved as PNG) — `notes.js:3966`
- [ ] ❌ Unsaved-draft autosave for the editor — `notes.js:2884`
- [ ] ⏳ First-open hint; reminder badge on the sidebar — `notes.js:78` · shortcuts-onboarding / notifications

### Tasks
_Unit: tasks._

- [x] ✅ Task list with search, sort, multi-select, bulk delete — `tasks.js:801` · GET /api/tasks
- [x] ✅ Create / edit from presets; AI-drafted task — `tasks.js:2827` · POST /api/tasks
- [x] ✅ Schedule, time and date pickers; output targets (chat, email, …) — `tasks.js:501`
- [x] ✅ Pause, resume, run now, pause all — `tasks.js:1856` · POST /api/tasks/{id}/pause
- [x] ✅ Run history and copyable logs — `tasks.js:1797` · GET /api/tasks/{id}/runs
- [x] ✅ Activity and Completed tabs with live timers — `tasks.js:2105`
- [x] ✅ Open a run's result in chat — `tasks.js:2518`
- [x] ✅ Revert a built-in task, clear its cache — `tasks.js:1908`
- [x] ✅ Urgent-email settings — `tasks.js:226`
- [x] ✅ Completion / failure notifications — `tasks.js:3125`
- [ ] ⏳ First-open onboarding — `tasks.js:55` · shortcuts-onboarding

### Theme
_Unit: theme._

- [x] ✅ Preset themes — `theme.js:2084` · PUT /api/prefs/theme
- [x] ✅ Custom themes: save, delete, import / export JSON — `theme.js:88` · PUT /api/prefs/custom-themes
- [x] ✅ Base and advanced colours with reset — `theme.js:199`
- [x] ✅ Harmony generator — `theme.js:220`
- [x] ✅ Font, density, text size, UI scale — `index.html:633`
- [x] ✅ Frosted glass — `index.html:656`
- [x] ✅ Background patterns (dots, synapse, rain, constellations, perlin flow, petals, sparkles, embers) with colour, intensity, size — `theme.js:1523`
- [x] ✅ Synced with the web app through the prefs API — `theme.js:484`
- [ ] ❌ Custom fonts from the local fonts folder — `theme.js:1125` · GET /api/fonts/custom
- [ ] ❌ Highlight the screen zone a colour affects while editing it — `theme.js:1389`

### Brain (memory & skills)
_Unit: brain._

- [x] ✅ Memories: list, search, category chips, sort, pin, inline edit, delete — `memory.js:685` · /api/memory
- [x] ✅ Memories: multi-select bulk delete; AI tidy — `memory.js:503` · POST /api/memory/audit
- [x] ✅ Memories: add, import from file with review, export JSON — `memory.js:1284` · POST /api/memory/import
- [x] ✅ Memory on/off — `index.html:316`
- [x] ✅ Skills: list, search, sort / filter, expand to SKILL.md, edit — `skills.js:624` · /api/skills
- [x] ✅ Skills: publish / draft, test runs with approvals and verdicts — `skills.js:1199` · POST /api/skills/{name}/test
- [x] ✅ Skills: audit all (with cancel); bulk approve / audit / delete / delete non-passing — `skills.js:1482` · POST /api/skills/audit-all
- [x] ✅ Skills: duplicate and necessity pills; view source — `skills.js:252`
- [x] ✅ Skills: import from URL, add by hand — `skills.js:1905` · POST /api/skills/import-from-url
- [ ] ❌ Built-in skills: view, edit, revert — `skills.js:467` · /api/skills/builtin/{name}
- [x] ✅ Settings: auto-memory, auto-skills, auto-approve, confidence threshold, max skills injected — `memory.js:197` · /api/prefs/*

### Settings
_Unit: settings (13 tabs; Users, System and Agent Tools are admin-only)._

- [x] ✅ Settings sidebar with groups and search — `settings/search.js:46`
- [x] ✅ Add Models: local endpoint (type, URL, key), test, network scan, Ollama default — `admin.js:801` · POST /api/model-endpoints
- [x] ✅ Add Models: API provider picker, key, proxy / direct mode, test — `index.html:1717`
- [x] ✅ Add Models: GitHub Copilot / ChatGPT device sign-in — `providerDeviceFlow.js:6` · /api/copilot/device/*, /api/chatgpt-subscription/device/*
- [x] ✅ Added Models: list, enable models, refresh, re-test all, clear offline, delete — `admin.js:469` · /api/model-endpoints
- [x] ✅ AI Defaults: default, utility, vision (with fallbacks), research and image models; image quality — `index.html:1537` · PATCH /api/auth/settings
- [ ] ❌ AI Defaults: text-to-speech provider, model, voice, speed, preview, clear cache — `index.html:1632` · /api/tts/*
- [x] ✅ AI Defaults: writing style extract and save — `index.html:1698` · POST /api/email/extract-style
- [x] ✅ Search: provider, test, results per query, URL / key / CX, fallbacks; deep-research limits — `index.html:1715` · PATCH /api/auth/settings
- [x] ✅ Integrations: API integrations, MCP servers, email (IMAP/SMTP), CalDAV, CardDAV, contacts import, OAuth — `index.html:2360` · /api/auth/integrations, /api/mcp/servers, /api/email/accounts, /api/contacts/*
- [ ] ❌ Integrations: password vault (configure, log in, unlock, lock, log out) — `settings.js:3467` · /api/vault/*
- [ ] ❌ Integrations: download the Codex / Claude plugin — `settings.js:3379` · GET /api/codex/plugin.zip
- [x] ✅ Email: accounts, settings, email tasks shortcuts — `index.html:2063`
- [x] ✅ Reminders: channel, from / to, ntfy, webhook, payload, AI synthesis persona, test, public URL — `index.html:2093` · PATCH /api/auth/settings
- [ ] 🟡 Appearance: sidebar / chat area / chat bar visibility — saved, but no screen reads them yet — `ui_visibility.js:13`
- [ ] ⏳ Appearance: sensitive blur (censor) — `censor.js:340` · shortcuts-onboarding
- [x] ✅ Shortcuts: rebind and reset — `settings.js:1653` · PATCH /api/auth/settings (keybinds)
- [x] ✅ Account: details, log out, change password, two-factor set-up / disable — `index.html:2045` · /api/auth/*
- [x] ✅ Agent Tools: tool-call limit, max steps, built-in tool toggles — `admin.js:1895` · GET/PUT /api/tools
- [x] ✅ Users: open signup, share model defaults, add user, privileges / limits / features, make admin, rename, remove — `admin.js:35` · /api/auth/users
- [x] ✅ System: feature flags, RAG knowledge base, webhooks, API tokens, directories — `admin.js:2414` · /api/auth/features, /api/personal/*, /api/webhooks, /api/tokens
- [x] ✅ System: terminal log viewer (search, level, limit, auto-refresh) — `admin.js:3126` · GET /api/diagnostics/logs
- [x] ✅ System: data backup export / import, danger zone — `admin.js:2839` · GET /api/export, POST /api/import, /api/admin/wipe/{kind}
- [x] ✅ Legacy CalDAV calendar config (covered by Calendar accounts) — `admin.js:2788` · /api/calendar/config

### Notifications & toasts
_Unit: notifications (⏳ in progress)._

- [x] ✅ In-app toasts — `ui.js:300`
- [ ] ⏳ System notification when a background chat finishes — `chatStream.js:256`
- [ ] ⏳ Background-stream completion toast with "open chat" — `chatStream.js:273`
- [ ] ⏳ Sidebar badges for unread email, due reminders, finished research — `sessions.js:2661`

### Shortcuts, onboarding, censor, accessibility
_Unit: shortcuts-onboarding (⏳ in progress)._

- [x] ✅ ⌘N new chat — `keyboard-shortcuts.js:50`
- [ ] ⏳ The other global shortcuts (⌘K search from anywhere, sidebar, favourite, delete chat, incognito, settings, focus input, open-tool keys) applied from the keybinds pref — `settings.js:1653`
- [ ] ⏳ Escape closes the top-most menu or window — `escMenuStack.js:39`
- [ ] ⏳ Guided tours and per-window hints — `tourHints.js:163`
- [ ] ⏳ Sensitive-data blur over AI output — `censor.js:132`
- [ ] ⏳ Accessibility helpers (focus traps, live regions) — `a11y.js:54`

### Native platform
_Units: mac-integration, companion, sparkle, bundle-slim, supervisor (⏳ in progress). No web equivalent._

- [x] ✅ Starts, attaches to, and stops its own Python backend — BackendSupervisor.swift
- [ ] ⏳ Supervisor: crash restart, log rotation, port fallback
- [ ] ⏳ Menu-bar item and global hotkey
- [ ] ⏳ macOS Services ("Send to Odysseus")
- [ ] ⏳ Phone companion pairing
- [ ] ⏳ Sparkle updates
- [ ] ⏳ Bundle size reduction

