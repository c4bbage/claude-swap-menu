# Claude Swap Menu

A tiny, native macOS menu bar utility for people juggling multiple Claude Code (Claude.ai OAuth) accounts: see each account's 5h/7d usage at a glance, and switch between them with one click — no `/logout`, no re-authenticating.

Built with Swift 6.2 + AppKit (`NSStatusItem`). Single lightweight binary, no Electron, no background daemon beyond the app itself.

## Why

If you rotate between 2-5 Claude Code accounts to spread out usage limits, the normal workflow is: open a browser, log out, log back in as someone else, repeat. This tool collapses that into a menu bar dropdown, while trying hard not to look like automation to Anthropic's own systems — see [Security posture](#security-posture) below.

## Features

- Menu bar status item showing the **current account's** live usage percentage and reset countdown (on hover) — normally the 5h window, but it switches to 7d whenever that one is the binding constraint (a weekly-limited account is not "fine" just because its 5h window is idle)
- Dropdown listing every imported account with 5h/7d usage bars, tier, and reset time
- One-click switch: replaces the `claudeAiOauth` entry in the `Claude Code-credentials` Keychain item, preserving any `mcpOAuth` sibling data untouched
- Distinct **limit-reached** state (a window at 100%), separate from "getting tight" — the two mean different things and no longer share an icon
- (With notification permission granted) a local notification when an exhausted window is due to reset (a maxed-out window, or a 7d window that was already tight), so you don't have to remember when the account you switched away from comes back. Scheduled from data already on hand — still zero network requests. It says the window *should* be reset, never a made-up "0%"
- Windows whose numbers are older than their own reset boundary say **when** they reset (`reset 2h10m ago (14:10)`) instead of just "reset"
- A separate "Manage Accounts" window for a fuller view + remove
- Everything is local. See below for exactly what network requests this app does and doesn't make.

## Security posture

This is the part that actually matters if you're trusting this tool with your Claude accounts:

- **No forged client fingerprints or headers.** No `axios`/`x-stainless`/User-Agent spoofing, no pretending to be the official Claude Code client.
- **Switching accounts makes zero network requests.** It's a local Keychain read-modify-write, full stop.
- **No token refresh, ever.** This app never calls the OAuth token endpoint. It also means it can't keep an idle account's credential alive: Claude Code rotates refresh tokens out-of-process, and if it rotates after our last local sync, the copy we hold is spent — switching to that account then lands you at `Login expired · Please run /login`. Recovery is the normal `/login` plus one click of "Import Current Session"; the app re-identifies it as the same account rather than creating a duplicate. The scheduler's 10-minute local Keychain re-sync narrows that window but cannot close it.
- **Usage numbers make zero *scheduled* network requests.** The only way this app currently gets live usage data is by reading Claude Code's own `statusline` payload from a local capture file — the same data Claude Code already computes for itself, with **no extra request added**. Accounts that aren't currently active in Claude Code show their last-known (potentially stale) numbers rather than being polled.
- **The only network call**: a single `GET /api/oauth/profile` (standard `Authorization: Bearer`, no exotic headers, no client-fingerprint mimicry) to resolve an account's email/account_id. This fires once per unique account on first import, and — since Claude Code sometimes rotates the refresh_token during normal use, not just on logout — it can also fire again if the app can no longer recognize the live session by refresh_token match, so it can re-identify and reclaim the same account instead of asking you to re-import by hand. It never fires on a fixed schedule and never polls — the background tick does re-check the Keychain every 10 minutes, but that check is local-only and can never trigger the probe.
- **Credentials never touch a plain file.** Access/refresh tokens live in their own Keychain item (`com.cgy.claudeswapmenu.credentials`), one entry per account, entirely separate from Claude Code's own item. `accounts.json` on disk holds only non-secret metadata (label, email, status flags) at `0600`.
- **Tokens never hit `argv`.** All Keychain writes go through `security -i` over stdin, so credentials never appear in `ps` output or shell history.
- No `ANTHROPIC_API_KEY` support, no cloud sync, no batch/automatic token refresh, no decrypting or reverse-engineering the official OAuth protocol.

None of this is a guarantee against account action from Anthropic — nobody outside Anthropic knows their detection heuristics. It's a deliberately conservative design choice, and the tradeoff is real: non-active accounts don't get live usage numbers unless you switch to them. See [`IMPLEMENTATION.md`](./IMPLEMENTATION.md) for the full reasoning and the specific incidents (real 429s, forced re-logins) that shaped these decisions.

## Install / Build

Requires macOS 13+ and Swift 6.2 (Xcode or Command Line Tools).

```bash
git clone https://github.com/<your-username>/claude-swap-menu.git
cd claude-swap-menu

swift build                 # debug build
./scripts/test.sh           # run the test suite
./scripts/package.sh        # release build + assemble ClaudeSwapMenu.app (ad-hoc signed)
```

The packaged app lands in `build/ClaudeSwapMenu.app`. Move it to `/Applications` or `~/Applications` and open it.

To have it start automatically at login (via a `launchd` LaunchAgent with auto-restart):

```bash
./scripts/install-agent.sh
```

`./scripts/uninstall-agent.sh` reverses that.

Since this isn't notarized with a paid Apple Developer ID, macOS Gatekeeper will flag the first launch ("Apple could not verify..."). Right-click → Open once to bypass, or `xattr -cr ClaudeSwapMenu.app`.

## Usage

1. Log into Claude Code with your first account, then click the menu bar icon → **Import Current Session**.
2. Log into a different account in Claude Code, click **Import Current Session** again.
3. Switch between them anytime via the dropdown, or from **Manage Accounts...**.

That's the whole workflow — no OAuth flow inside this app, no separate login.

### Getting live usage numbers

By default you'll see usage for whichever account you last imported/switched to, refreshed from Claude Code's own statusline data. To wire that up (optional, and it edits your `~/.claude/statusline-command.sh`):

```bash
# See scripts/statusline-probe.sh header for the exact one-line integration.
```

Without this, you'll still see accounts, switch between them, and see whatever usage numbers were captured the last time each account was active — just not live-updating for accounts you're not currently on.

## Project structure

```
Sources/
├── AccountCredentials/   # Keychain read/write, account vault, switch/import/remove
├── UsageService/         # usage snapshot parsing + local caching (no live API calls)
├── AppScheduler/         # low-frequency local refresh loop, backoff, state classification
├── MenuUI/                # status item, dropdown menu, account management window
└── App/                   # startup wiring
```

See [`IMPLEMENTATION.md`](./IMPLEMENTATION.md) for a detailed, module-by-module walkthrough — including the real bugs found and fixed along the way (why field-dropping broke re-login after switching, why a naive retry design got the project rate-limited, why status classification needed to know about reset times), not just the current end state.

## What this doesn't do

- No `ANTHROPIC_API_KEY` / API-key account management — Claude.ai OAuth accounts only
- No automatic account switching based on usage thresholds
- No cloud sync between machines
- No decrypting, reverse-engineering, or reimplementing Anthropic's OAuth protocol

## Related projects

If you also use Codex/OpenAI or want a more feature-complete (and more request-heavy) multi-account manager, look at [CodexBar](https://github.com/steipete/CodexBar) (multi-provider usage viewer) and [claude-swap](https://github.com/realiti4/claude-swap) (the more mature, actively-maintained Claude-specific account switcher this project's name nods to). Both make real, scheduled API calls and, in CodexBar's case, automate the official CLI directly — worth knowing before you decide which tradeoff you want.

## License

MIT — see [`LICENSE`](./LICENSE).
