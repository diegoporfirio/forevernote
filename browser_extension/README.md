# ForeverNote Quick Capture extension

This Manifest V3 Chromium extension extracts the active page (or selected text)
with `chrome.scripting` and opens ForeverNote with `captureTitle`, `captureUrl`,
and `captureText` query parameters. The web app consumes those parameters once
after the vault unlocks and creates the note locally, so no CORS proxy or
third-party server is involved.

## Install (developer mode)

1. Open `chrome://extensions` (or `brave://extensions`).
2. Enable **Developer mode**.
3. Click **Load unpacked** and select this `browser_extension/` folder.
4. Open the extension popup and set the ForeverNote web URL (for example
   `https://notes.example.com/` or `http://localhost:8080/`).

Use **Capturar página** to send the visible article/main text or **Capturar
seleção** to send only the selected text. Long captures are truncated to fit
browser URL limits.
