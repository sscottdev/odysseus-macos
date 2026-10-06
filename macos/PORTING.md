# Porting a web area to the native app

The macOS app is a SwiftUI client for the same Python backend the web UI uses.
Every web feature gets a native screen; the app never opens a browser or embeds
a web view. The web code in `static/` is the spec: read it for behaviour, the
routes in `routes/` for the API, and copy both.

## Where code goes

| What | Where |
| --- | --- |
| The area's screens | `macos/Sources/Odysseus/Features/<Area>/` (replace the placeholder view, keep its type name) |
| The area's API calls | `swift/OdysseusKit/Sources/OdysseusKit/API+<Area>.swift`, an `extension OdysseusClient` |
| Response types | same API file, `public struct … : Decodable, Sendable` |
| Tests | `swift/OdysseusKit/Tests/OdysseusKitTests/<Area>Tests.swift` (request building, decoding real-shaped fixtures) |

Do not edit shared files (`AppModel.swift`, `Theme.swift`, `DesignSystem/`,
`SidebarView.swift`, `Feature.swift`, `OdysseusClient.swift`, `API.swift`). Other
areas are ported in parallel. If you need a new shared component, build it inside
your area folder and say so in your report so it can be promoted.

## Look and feel

Match the web area's layout and behaviour, rendered with the design system:

- Colours only from `@Environment(ThemeStore.self)` → `theme.palette` (`bg`, `fg`,
  `panel`, `border`, `accent`, `tint(%)`, `muted`, `codeBg`). No hex in features.
- Type: `.font(.ody(size, weight))` (Fira Code) for UI; `.odySans` only for
  screen titles. Web sizes are small: 10–13pt.
- Components in `DesignSystem/Components.swift`: `FeatureScreen` (screen frame
  with title + toolbar), `OdyPanel`, `SectionHeader`, `OdyRow`, `OdyButton`,
  `OdyIconButton`, `OdyField`, `OdyTextArea`, `.toggleStyle(.ody)`, `EmptyState`,
  `Loadable` + `LoadState` for first loads.
- Radii 6 (controls) / 10 (panels); 1px borders; motion `Motion.fast`/`Motion.spring`.
- Every icon-only control gets an `accessibilityLabel`.

## API

`OdysseusClient` helpers for extensions (`API.swift`): `getJSON`, `sendJSON`,
`sendForm`, `call`, `upload`, `data`, `url`. Check each route's real signature —
many FastAPI routes take `Form(...)`, not JSON. Decode only fields you use; make
uncertain ones optional. Use `JSONValue` for free-form payloads.

## Running it

**Shared backend (default).** Many agents port in parallel, so one test backend is
shared: `http://127.0.0.1:7900` (auth off, Apfel registered, ChromaDB on 8200). Point
the app at it with `ODYSSEUS_PORT=7900`; the app sees a live server and attaches
instead of starting its own. Don't stop it. Prefix data you create with your area
name so it's recognisable. Only agents that change Python code run their own
backend, as below. Build with `swift build -j 4` to keep memory in check.


Each porting worktree gets its own ports and scratch data, so several can run at once:

```sh
cd macos && swift build
AUTH_ENABLED=false ODYSSEUS_DEV_REPO=$PWD/.. ODYSSEUS_DEV_PYTHON=/Users/sean/orca/odysseus/venv/bin/python \
ODYSSEUS_PORT=<port> CHROMADB_PORT=<chroma port> ODYSSEUS_DATA_DIR=<scratch>/data ODYSSEUS_LOG_DIR=<scratch>/logs \
"$(swift build --show-bin-path)/Odysseus" &
```

Apple's on-device model is served by Apfel on 127.0.0.1:11435; register it with
`curl -X POST http://127.0.0.1:<port>/api/model-endpoints -d name=Apfel -d base_url=http://127.0.0.1:11435/v1`.
Seed data through the API, not the database. Screenshot the window with
`screencapture -o -x -l <window id>` (window id via `CGWindowListCopyWindowInfo`
for the app's pid) and compare against the web area's layout.
Quit the app with `kill -TERM <pid>`; it stops its backend.

## Done means

- Every user-visible capability of the web area works natively (list them, with the
  web file they came from).
- `swift build` (macos/ and swift/OdysseusKit) has zero warnings; `swift test` passes.
- A screenshot of each main screen, checked against the design rules above.
