<div align="center">

<img src="docs/images/icon.png" width="80" height="80" alt="Renn icon">

# Renn

**Show it. Say it. Hand it to your AI.**<br>
Think out loud in any Mac app, sketch over what you mean, and hand the whole walkthrough, seen and spoken, straight to your AI agent, Linear or GitHub Issues.

[tryrenn.dev](https://tryrenn.dev)

</div>

---

The best context lives on your screen and in your head: a layout you want changed, a reference you like, an idea mid-flow, a page that feels wrong.

Writing it all down kills your momentum: stop, take a screenshot, type out what you were looking at, repeat five times. Half the time the details never make it — and when they do, your AI agent still has to guess what you meant.

**Renn gets out of your way.** Hit `⌘⇧R`, use any app, talk naturally, sketch what you mean, and hand the whole walkthrough to Claude, Codex, Grok, Antigravity, VS Code, Linear, or GitHub Issues in one click.

<div align="center">

### [**Download Renn for Mac (.dmg)**](https://github.com/saisharan221/renn/releases/latest/download/Renn.dmg)

Signed and notarized by Apple · Requires **macOS 14+ on Apple silicon** · Updates in one click · [All releases & checksums](https://github.com/saisharan221/renn/releases)

</div>

Or build from source (needs Apple's free Command Line Tools, `xcode-select --install`):

```sh
git clone https://github.com/saisharan221/renn.git && cd renn && ./scripts/install-local.sh
```

<div align="center">

<sub>Builds locally, installs to <code>/Applications/Renn.app</code>, and opens in your menu bar (<a href="docs/RELEASING.md">how releases work</a>).</sub>

<br>

<a href="https://tryrenn.dev">
  <img src="docs/images/demo.webp" alt="Live Renn walkthrough demo: press Command-Shift-R to talk, Command-Shift-P to draw a red box and underline on screen, Command-Shift-E to review with AI Vision summary and expected behavior, and ship a two-layer ticket to Linear">
</a>
<br>
<sub>Live 23-second walkthrough — <a href="https://tryrenn.dev">watch the full 60fps demo with voiceover on tryrenn.dev ↗</a></sub>

</div>

## Why Renn

- **One walkthrough, not five interrupted write-ups.** Keep browsing and talking naturally — every word is transcribed on your Mac when you end the session and synced to every page, click, and a lightweight local H.265 recording.
- **Sketch what you mean — zero forms.** Press `⌘⇧P` to freeze the screen, circle what you mean or draw an arrow to where it should go while still talking, hit `Return`, and keep moving. Nothing to type.
- **Full context for AI agents *and* non-technical teammates.** Your co-founder uses **Claude Desktop**, which Renn connects on its own; engineers use **Claude Code, Codex, Grok, Antigravity, or VS Code** over local MCP. No cloud uploads, no browser-extension lock-in, works on any Mac app or browser.

> **Coming from Nit?** Just open Renn. The first launch brings over your sessions, API keys, speech model and settings, and moves connected AI apps to `renn`. `~/.nit` stays as it was. macOS asks for Screen Recording, Accessibility and Microphone once more, since it is a new app to it.

## How it works

1. **Start** · `⌘⇧R` · Use any app and think out loud. Renn quietly records your narration, clicks, URLs, and a lightweight screen video (`~3 MB/min`). Nothing is transcribed yet, so your Mac stays cool.
2. **Sketch & point** · `⌘⇧P` · Screen freezes instantly without stopping your voice. Box an element (`1`), circle it (`2`), draw an arrow (`3`), or drop a Post-it note (`4`), hit `Return` (or `Space`), and drop right back into your app.
3. **Hand it off** · `⌘⇧E` · Review opens at once and your words are transcribed in one pass. Check your unified timeline — playable video, editable transcript, and anchored sketches — then let your AI pull it via MCP, copy the brief, or ship structured tickets straight to Linear or GitHub Issues.

> **Just one thing?** Click **Quick Pin** in the menubar, draw, and hit `Return`. It goes straight to your clipboard, words included, so you can paste it into your agent. **Settings → Capture → Advanced** can end whole sessions that way too.

> **Can't talk?** Press `4` and click to drop a typed note, or `N` to add one to what you just drew. No microphone needed.

> You don't even have to sketch or pin anything — talking through a session produces a complete, timestamped walkthrough your AI can act on.

<p align="center">
  <img src="docs/images/live-capture.png" alt="A frozen screen with box #1, a freehand sketched circle and an arrow, the minimal Sketch/Box/Arrow/Undo/Done dock with live voice waveform, and the 34pt bottom floating pill">
</p>

## Let your AI agent take it from there

<p align="center">
  <img src="docs/badges/claude-desktop.svg" height="32" alt="Claude Desktop">
  <img src="docs/badges/claude-code.svg" height="32" alt="Claude Code">
  <img src="docs/badges/codex.svg" height="32" alt="Codex">
  <img src="docs/badges/cursor.svg" height="32" alt="Grok">
  <img src="docs/badges/antigravity.svg" height="32" alt="Antigravity">
  <img src="docs/badges/vs-code.svg" height="32" alt="VS Code">
</p>

Once Renn is in your Applications folder, it connects the AI apps it finds each time it opens. **Settings → AI Apps** lets you disconnect any of them, and Renn won't connect those again unless you ask. Then ask your agent:

> *"Pull my latest Renn session and work through what I pointed out."*

Your agent gets the full timestamped transcript, annotated Retina screenshots, page URLs, click trail, console/API errors, and recording path over local stdio MCP (`~11 ms`, no background server). For any other MCP client, click **Copy Config**.

<p align="center">
  <img src="docs/images/settings-ai-apps.png" width="720" alt="Renn Settings showing AI Apps with real brand logos for Claude Desktop, Claude Code, Codex, Grok, Antigravity and VS Code and one-click Connect buttons">
</p>

### It remembers

Every session adds to a memory on your Mac that all your AI apps share. Ask *"what did I say about the billing page?"*, or let your agent look up a project before it changes anything. Click **Save as rule** on a pin, or tell your agent a preference that should last, and every later session on that project starts with it. Review also shows when you have pinned something on the same page before.

## Or ship structured tickets to Linear or GitHub Issues

- **Clean to read, complete to act on:** the description keeps to what you saw, what you expected, the page link, and one annotated screenshot. The first comment adds the zoomed crop, click-by-click repro steps, and (with the optional [Web Bridge](#optional-web-bridge)) the exact React component, console errors, and failed API calls.
- **Per pin or whole walkthrough:** file one issue per pin, or group the entire session into one ticket with its full timeline and, in Linear, the screen recording (up to 45 MB).
- **Safe to retry:** links every created issue back onto the pin so shipping again never creates duplicates.
- **Stays current:** rewrite a shipped pin, or edit it and click **Update**, and the same issue and comment are updated in place.

Add your Linear key once in **Settings → Integrations** (stored in `~/.renn/credentials.json`, readable only by you).

For GitHub, enter `owner/repo` in **Settings → Integrations**. If you use the `gh` command line tool, you're already logged in; otherwise add a token with read and write access to Issues and Contents. Screenshots are committed to a separate `renn-assets` branch that shares no history with your code, and recordings stay on your Mac.

## Optional Web Bridge

Pins can carry the page's console errors, failed `fetch` requests and React component names.

- **Chrome, Arc, Brave, Edge:** click **Browser Extension…** in **Settings → Capture** and follow the three steps. It then works on every `http://localhost` page, with nothing to add to your app. To use it on another site, open the site, click the extension and choose **Enable on …**; it has no access to that site until you do. Sites whose security policy blocks connections to `127.0.0.1` can't report.
- **Safari, Firefox:** click **Copy Snippet** in **Settings → Capture → Advanced** and add [`web/renn-bridge.js`](web/renn-bridge.js) to your local dev app.

Renn listens strictly on `127.0.0.1:47892` and only while a session is active. The bridge never reads headers, cookies, bodies, or typed inputs.

## More

<details>
<summary><b>Manual MCP config & CLI</b></summary>

<br>

```json
{
  "mcpServers": {
    "renn": {
      "command": "/Applications/Renn.app/Contents/MacOS/Renn",
      "args": ["--mcp"]
    }
  }
}
```

Reads sessions with `renn_get_latest_session`, `renn_get_session` and `renn_list_sessions`, and memory with `renn_recall` and `renn_get_project_context`. `renn_save_note` saves a rule for a project and `renn_delete_note` removes it. Renn doesn't even need to be running.

**Claude Code** also gets a project's saved rules by itself at the start of every session, through a `SessionStart` hook that connecting adds to `~/.claude/settings.json` and disconnecting removes. It goes by the names of the folder and its git remote, or the site in `package.json`'s `homepage`, so save a rule under one of those. Rules saved for `localhost` could belong to any project and are only found by asking. Other apps ask Renn when they need to.

```sh
alias renn=/Applications/Renn.app/Contents/MacOS/Renn

renn --latest      # newest session as Markdown
renn --list        # recent sessions as JSON
renn --show <id>   # specific session as Markdown
```

</details>

<details>
<summary><b>Privacy & performance by design</b></summary>

<br>

- **Featherweight native Swift:** ~14 MB app, zero Electron. Keyframe sessions are ~1–3 MB, plus ~3 MB/min for 10 fps hardware H.265 video (turn it off in the menubar for a steps-only session).
- **Offline speech by default:** [WhisperKit](https://github.com/argmaxinc/WhisperKit) runs on the Apple Neural Engine (~218 MB one-time model download), once per session, and leaves memory after 5 idle minutes.
- **Optional cloud speech:** Choose Groq or OpenAI in **Settings → Capture → Advanced** and add your own API key, kept in `~/.renn/credentials.json` (`0600`, like `~/.ssh`). Audio is then sent when you end a session. Switching later never uploads something you recorded before. If the service fails, a downloaded Whisper model takes over.
- **Your voice isn't kept:** The recording is deleted as soon as it is transcribed, or if that fails, you quit, or the app crashes (at the next launch).
- **On-device rewrite:** On macOS 26 with Apple Intelligence, dictated pins become clear tickets, and every session gets a short title, with Apple's local model. No API key, no download, nothing leaves your Mac.
- **Optional cloud summaries:** Choose Anthropic, OpenAI or Groq under **Settings → Capture → Advanced → Ticket summaries** to have the whole walkthrough written up at once, with a summary on top. OpenAI and Anthropic also look at your annotated screenshots, so "this button here" becomes the button's real name. They get redacted transcript text, page details, recent steps and up to 6 annotated screenshots; Groq gets no screenshots, and none of them get audio. Turn off **Include annotated screenshots** to send only text. Adding an OpenAI or Groq key for speech turns this on too; pick **Apple Intelligence** to stay offline. If the service fails, Apple's model takes over.
- **No cloud backend:** Everything lives in `~/.renn/` until you choose to copy, pull via MCP, or ship to Linear or GitHub.
- **Automatic scrubbing:** Recognized tokens, keys, and OAuth redirect parameters are redacted from URLs and transcripts before saving. Raw keystrokes are never logged, and video/keyframes pause automatically during macOS Secure Input (password fields).
- **Memory follows your sessions:** `~/.renn/memory.sqlite` (`0600`) holds only what an export would show. Delete a session or pin and its words are erased from the file too. Rules you saved stay.
- **You control what leaves your Mac:** Uncheck pins or delete any line of your transcript in Review before exporting — removed speech is cleared from linked pins too.

</details>

<details>
<summary><b>Build a signed team DMG & run tests</b></summary>

<br>

Requires an Apple Developer account with a *Developer ID Application* certificate in your Keychain:

```sh
# One-time notarytool credentials setup
xcrun notarytool store-credentials renn

DEVELOPER_ID="Developer ID Application: <Name> (<TEAMID>)" \
NOTARY_PROFILE=renn VERSION=2.0.0 \
  ./scripts/notarize-dmg.sh   # → dist/Renn-2.0.0.dmg
```

**Building locally?** Create a self-signed *Code Signing* certificate named `Renn Local Dev` in Keychain Access and trust it for code signing.
`build-app.sh` picks it up automatically (a `Nit Local Dev` or `Pinpoint Local Dev` one from before the renames works too), so macOS keeps your Screen Recording, Accessibility and Mic permissions across rebuilds.

Run the test suite:

```sh
D=/Library/Developer/CommandLineTools/Library/Developer
swift test -Xswiftc -F$D/Frameworks -Xlinker -rpath -Xlinker $D/Frameworks -Xlinker -rpath -Xlinker $D/usr/lib
```

Architecture & performance budgets live in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

</details>

## License

MIT — see [LICENSE](LICENSE).
