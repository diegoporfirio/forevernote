# Quick capture and sharing

ForeverNote accepts captures from several entry points, all stored locally in
the encrypted vault:

- **Desktop shortcuts:** `Ctrl/Cmd+Shift+N` opens the quick capture dialog;
  `Ctrl/Cmd+K` opens the quick switcher. Both are available from the app shell.
- **Sidebar:** **Captura rápida** opens the same dialog with an optional title,
  text/URL field and notebook selector.
- **Android share sheet:** `MainActivity` accepts `ACTION_SEND` with
  `text/plain` and forwards the shared text through the
  `forevernote/share_target` method channel.
- **iOS:** the app registers the `forevernote://capture` URL scheme
  (`text`, `captureText`, `url`, `captureUrl`, `title`, `captureTitle`). Use a
  Shortcut or a share shortcut to open
  `forevernote://capture?text=...`; the payload is consumed after unlock.
- **Browser extension:** see `browser_extension/README.md`. The extension
  extracts the page with `chrome.scripting` and opens the web app with
  `captureTitle`/`captureUrl`/`captureText` query parameters, avoiding CORS and
  generic proxies. The app consumes the parameters after the vault unlocks and
  creates the note locally.

If a capture is a single HTTP(S) URL on a native platform, ForeverNote attempts
the existing bounded Web Clipper conversion; otherwise it creates a plain text
note with the source link.
