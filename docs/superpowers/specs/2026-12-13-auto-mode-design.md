# Auto mode for /work (design)

## Why

Longer, multi-step `/work` tasks should run to the end without the user pressing Enter at each step, and without stopping at an arbitrary 30-step cap while they're still making progress.

## What the user gets

- **`/hands-free`** turns auto mode on or off. It's off by default, stays as set across launches, and shows in `/status`. While it's on, the pill's task row says "Auto". *(The name is my call: `/auto` is already the "Claude, offline backup" command.)*
- **No permission prompts in auto mode.** Every action is allowed except the never-allowed list (`Policy` deny rules: password managers, Keychain, terminals, Disk Utility, security and privacy settings, system permission prompts, password and secret fields, card numbers, secure input, a locked screen, CAPTCHA, Force Quit). These are skipped too:
  - **Asked every time today:** Delete, Send, Buy and the like, quitting apps, ⌘Q-type shortcuts, and pointer clicks. Pointer clicks move the user's pointer without warning, which overrides the Phase 0 decision for auto mode only.
  - **Asked once per app today:** the first action in an app, and bringing forward, opening or hiding apps.
  - Each skipped prompt is still written to the audit log, with approver `auto`.
- **Self-monitoring instead of a fixed cap:**
  - Claude reports progress with `checkpoint` every few steps, and its instructions say so.
  - A checkpoint counts as progress if something on screen changed since the last one. Each one that counts adds **15 steps** to the budget, starting from 30.
  - The stuck checks stay as they are: the same action 3 times, 3 failures in a row, 4 actions in a row that change nothing.
  - **Hard ceiling in auto mode:** 300 steps and 30 minutes. The screenshot limit rises from 15 to 60.
  - When a limit trips, Claude gets one chance to call `finish` with a summary, as now.
- **Unchanged:** Esc, the panic hotkey, pausing when the user takes over, `/resume`, `/stop`, the lock-screen and secure-input halts.

## Goals, non-goals, anti-goals

- **Goal:** a hands-free task of 50+ steps finishes when it's making progress, and stops with a summary when it isn't.
- **Non-goals:** new tools; shell, file or network access; changing ask mode (auto off), which keeps today's prompts and the fixed 30-step, 4-minute limits.
- **Anti-goals:**
  - auto mode reaching anything on the never-allowed list;
  - a task running past the ceiling;
  - a skipped prompt leaving no audit line.

## Approaches considered

1. **Progress earns more steps** (chosen): ties the limit to real progress. It relies on Claude reporting progress, so its instructions require it.
2. **No step count, only stuck checks and a time ceiling:** simpler, but a task that changes things without getting closer runs until the ceiling.
3. **Claude estimates up front and can ask for more:** first guesses are often wrong, and it turns back into a fixed cap.

## How it's built (builder's calls)

- **Policy:** `Policy.Context` gains `auto: Bool`. When true, any `.ask` decision becomes `.allow`, and the deny rules are checked first, as now. Unit tests cover every ask rule allowed under auto and every deny rule still denied.
- **Watchdog:**
  - gains `extend(by:)` and a hard `ceilingSteps` / `ceilingDuration`;
  - the router calls `extend` on a checkpoint when the change counter moved since the previous checkpoint;
  - unit-tested.
- **Prompt:** auto mode adds one line to the agent prompt, telling Claude to call `checkpoint` with concrete progress every 5–10 steps, and that progress earns more steps.
- **`ask` tool:** Claude's questions to the user aren't permission prompts, so they stay available in auto mode (my call). If unanswered, they time out as now.
- **Setting:** `Settings.handsFree` in UserDefaults, the `/hands-free` command, and a `/status` row.
- **Tests:** a `--do-script` section for auto mode (a destructive click runs without a prompt, a secure field is still refused, a checkpoint extends the budget, the ceiling still stops it); one live-suite task in auto mode; existing tests unchanged with auto off.
