# Pill

A tiny floating pill for asking Claude things on your Mac. Double-tap **Shift** anywhere, type, press **Enter**, and a short answer streams into the pill, right next to your cursor.

- Starts as an empty pill and grows to fit what you type and the answer.
- Follows your cursor and stays above other windows, including full-screen apps and every Space.
- Never takes focus: the app you're in keeps its keyboard focus, caret and menu bar. Pill borrows your keystrokes while you type in it and hands them back when you click anywhere, switch apps or close it (double-tap **Shift** to resume typing). Needs Accessibility; see [Permissions](#permissions).
- Answers come back as a short paragraph rather than a long bulleted list.
- You can reply: type over your question to send a follow-up. Closing the pill starts a fresh conversation next time.
- `/screen` sends a capture of your screen with your question.
- Works offline with a small local model (Qwen3 1.7B), if you install it.
- Hidden from screenshots and screen sharing by default (`/hide off` to change).

## Requirements

- macOS 15 or later (Apple silicon or Intel)
- [Claude Code](https://claude.com/claude-code) installed and signed in. Pill runs the `claude` CLI behind the scenes, so it uses your existing Claude plan; no API key needed.

## Install

1. Download `Pill-<version>.dmg` from [Releases](../../releases) and drag **Pill** into **Applications**.
2. Pill isn't notarized by Apple, so macOS blocks the first launch. Try to open it once, then click **Open Anyway** in **System Settings → Privacy & Security**. Or, in Terminal:
   ```bash
   xattr -dr com.apple.quarantine /Applications/Pill.app
   ```
3. Open Pill. It shows a short welcome; after that, double-tap **Shift** to bring it up.

Pill has no Dock or menu bar icon. Type `/quit` in the pill to quit it.

## Using it

| Key | Action |
| --- | --- |
| Double-tap **Shift** | Open / close the pill |
| **Enter** | Send |
| **Shift+Enter** | New line |
| **Esc** | Close (ends the conversation) |
| **Double-tap Shift** (pill open, you clicked elsewhere) | Put typing back in the pill |
| **⌘C** (nothing selected) | Copy the answer (just the code, if it has code) |
| **↑ / ↓**, **Tab** | Pick a slash command |
| **↑ / ↓**, **Page Up / Down** | Scroll a long answer |

### Slash commands

| Command | What it does |
| --- | --- |
| `/screen` | Ask about what's on your screen (type your question after it) |
| `/long` | A detailed answer, 2–4 paragraphs (type your question after it) |
| `/highlight` | Ask about the text you had highlighted in the app you were in (type your question after it) |
| `/clip` | Ask about the text or image you copied (type your question after it) |
| `/last` | Bring back your last conversation, even after a restart |
| `/haiku`, `/sonnet`, `/opus` | Choose the Claude model (default Sonnet) |
| `/auto` | Claude normally, the offline model when there's no internet (default) |
| `/local` | Always use the offline model |
| `/claude` | Always use Claude |
| `/hide` | Toggle hiding from screenshots and screen sharing |
| `/top` | Toggle staying above everything vs. just above normal windows |
| `/new` | Start a new conversation |
| `/login` | Toggle starting Pill when you log in |
| `/status` | Show current settings |
| `/help` | List commands |
| `/quit` | Quit Pill |

Every command is one word. For `/haiku`, `/sonnet`, `/opus`, `/local`, `/claude` and `/auto`: **Enter** switches for the rest of the conversation (until you close the pill), while **Tab** makes a tag that applies to just that one message, e.g. `[/opus] explain this proof`. **Shift+Enter** makes it your saved default. A note under the answer shows when a different model answered.

 **Tab** (or Enter) on a highlighted command turns it into a tag in front of your message, like `[/screen] what app is this`; typing `/screen ` with a space does the same. **Backspace** at the start of the line removes the tag.

### Permissions

**Screen Recording** (for `/screen`):

The first `/screen` asks macOS for permission. Allow Pill in **System Settings → Privacy & Security → Screen & System Audio Recording**, then reopen Pill.

**Accessibility** (recommended): lets you type into Pill without taking focus from the app you're in, and lets `/highlight` read the text you've highlighted there (some apps don't share their selection; copy and use `/clip` there). Pill asks the first time it opens; allow it in **System Settings → Privacy & Security → Accessibility**, then quit Pill (`/quit`) and open it again. Until then Pill still works, but it takes the keyboard while it's open. `/status` shows which mode is active.

While Pill is borrowing keys, ⌘ shortcuts other than editing ones (⌘C/V/X/A/Z, ⌘ with arrows or Delete), Ctrl combinations and F-keys still go to your app. When a password field has macOS's secure input on, keystrokes can't be borrowed, so Pill takes the keyboard that time and tells you; input methods (e.g. Chinese or Japanese) aren't supported while borrowing.

If your System Settings won't open and SIP is disabled, `scripts/grant-permissions.sh` grants both from Terminal (`sudo ./scripts/grant-permissions.sh`). It writes to the system permissions database, so only use it if you know what that means.

## Offline model (optional)

Pill can answer without internet using Qwen3 1.7B through llama.cpp. Small models get facts wrong more often than Claude, so double-check anything important.

```bash
brew install llama.cpp
```

```bash
mkdir -p ~/Library/Application\ Support/Pill && curl -L -o ~/Library/Application\ Support/Pill/Qwen3-1.7B-Q4_K_M.gguf https://huggingface.co/unsloth/Qwen3-1.7B-GGUF/resolve/main/Qwen3-1.7B-Q4_K_M.gguf
```

The model file is about 1.1 GB. Pill starts the model server on first use (a few seconds) and stops it when Pill quits.

## Build from source

Needs only the Xcode Command Line Tools (`xcode-select --install`).

```bash
./build.sh
```

```bash
./make-dmg.sh
```

`build.sh` makes a universal `Pill.app`; `make-dmg.sh` also packages it as a DMG.

### Self-tests

The app has a headless test mode that never takes your keyboard. It saves PNG snapshots of the pill (drawn by the app itself, so no Screen Recording is needed) and prints `SELFTEST` lines:

```bash
Pill.app/Contents/MacOS/Pill --selftest /tmp/pill "What is 2+2?" --then "Times ten?"
```

Other modes: `--local` (offline model), `--scroll` (with a `/long` question), `--commands` (command list, tags, model switching), `--typing` (measures text wrapping while typing), `--keystest` (typing, editing and pass-through keys routed as the event tap routes them, with the panel never key), `--capturetest` (records the screen while toggling `/hide` and checks the pill appears in the recording only when it's off; needs Screen Recording, so launch it with `open -n Pill.app --stdout <file> --args …`) and `--edge` (retry after errors, offline images, a 20k-character paste, a very long answer, and offline-model start-up).

### Focus demo

`demo/focus-test.html` is a page with a question box that shows, live, whether its window and box have focus and how many keys reach it. Open it in a browser, click the box, then double-tap Shift and type in Pill: the page should stay focused and its key count shouldn't move.

## Privacy

- Your questions go to Claude through your own Claude Code login. Pill doesn't store them; conversations exist only while the pill is open.
- `/screen` captures the display under your cursor (Pill's own window excluded) and sends it to Claude with that one message.
- Local-model questions never leave your Mac.
