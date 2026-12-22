<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/hero-dark.png">
    <img src="docs/hero-light.png" width="100%" alt="Tally on a MacBook: the menu bar window has tabs for All, Claude and Codex, today's cost, each tool's weekly limit, 30 days of bars and one day split by model, with the medium widget on the desktop">
  </picture>
</p>

- **Tools:** Claude Code, Codex, Gemini CLI, OpenCode and Copilot CLI. Each one you use gets a tab, and All adds them up.
- **Cost:** today, this month and the last 30 days, at API list prices. Click a bar to split that day by model.
- **Limits:** your 5-hour and weekly limits, when they reset, and when you'll run out at your current pace.
- **History:** Claude Code deletes transcripts after 30 days by default. Tally keeps the token counts, so your history keeps growing.
- **Private:** Tally makes no network requests. It reads files already on your Mac.

## What it tracks

| Tool | Cost | Limits | Where it reads |
|---|---|---|---|
| Claude Code | Yes | Yes, after [a short setup](#show-your-claude-limits) | `~/.claude/projects` |
| Codex | Yes | Yes | `~/.codex/sessions` |
| Gemini CLI | Yes | No | `~/.gemini/tmp` |
| OpenCode | Yes | No | `~/.local/share/opencode` |
| Copilot CLI | Yes | No | `~/.copilot/session-state` |

A tool gets a tab once you've used it in the last 30 days. If you only use one, there are no tabs.

> [!NOTE]
> Claude Code and Codex were checked against months of real sessions. Gemini CLI, OpenCode and Copilot CLI were built from their published log formats and tested on sample files, so [tell me](https://github.com/Jynx-hub/tally-usage/issues) if a number looks wrong.

Cursor isn't supported, because its local files don't appear to include token counts.

## Install

You need macOS 14 or later and at least one of the tools above.

### With your coding agent

Paste this into Claude Code, Codex or any agent that can run commands on your Mac:

```text
Install Tally on this Mac. It's a free, open source menu bar app that shows what my AI coding tools would cost at API prices: https://github.com/Jynx-hub/tally-usage
It isn't notarized by Apple, and macOS doesn't warn about that when you download with curl.

1. With curl, download Tally.zip and Tally.zip.sha256 from the latest GitHub release, and check that they match.
2. Unzip it and put Tally.app in /Applications. If there's already a Tally.app with the bundle ID io.github.jynx-hub.tally, quit it and replace it. If it's a different app, ask me first.
3. Open it with this, so it doesn't inherit your session's environment: env -i /usr/bin/open /Applications/Tally.app
4. If I use Claude Code, ask whether I want my Claude limits in Tally. If I do, follow "Show your Claude limits" in the README. Back up my settings first, and keep any status line I already have.

If macOS blocks Tally, tell me instead of changing any security settings. When it's running, tell me to look in my menu bar.
```

### Download

1. Get `Tally.zip` from the [latest release](https://github.com/Jynx-hub/tally-usage/releases/latest) and unzip it.
2. Move `Tally.app` to your Applications folder and open it.
3. If you downloaded it in a browser, macOS will say it can't verify the app, because Tally isn't notarized by Apple. Open **System Settings → Privacy & Security**, scroll down, and click **Open Anyway**. You only do this once per version.

Tally then appears in your menu bar. The first scan reads your whole history, which can take a minute if it's large.

### Build it yourself

This skips the macOS warning and needs no Apple developer account. You need [Xcode](https://apps.apple.com/app/xcode/id497799835) 26 or later and [Homebrew](https://brew.sh).

```bash
brew install xcodegen
git clone https://github.com/Jynx-hub/tally-usage.git
cd tally-usage
scripts/build.sh --install
```

<a id="show-your-weekly-limit"></a>

## Show your Claude limits

Codex limits show up on their own. Claude Code only shares your limits with its [status line](https://code.claude.com/docs/en/statusline), so Tally has to be part of it. Limits are available on Claude subscriptions such as Pro and Max, not with API key billing. Without them, the menu bar shows today's cost instead.

Add this to `~/.claude/settings.json`:

```json
{
  "statusLine": {
    "type": "command",
    "command": "/Applications/Tally.app/Contents/MacOS/Tally --statusline"
  }
}
```

**Already have a status line?** Keep it. Put your current command after `--` and it will look the same as before:

```json
"command": "/Applications/Tally.app/Contents/MacOS/Tally --statusline -- ~/.claude/statusline.sh"
```

A script with arguments works the same way, such as `-- bash ~/.claude/statusline.sh --compact`. If your command uses pipes, `&&` or `$variables`, put all of it in single quotes after the `--`. If it already has single quotes in it, save it as a script instead.

Limits show up within a minute of Claude's next reply in a terminal session. If you use [T3 Code](https://t3.codes), Tally also reads limits from its logs, with no setup.

## Pick what the menu bar shows

The menu bar follows the tab you leave open: that tool's weekly limit, or today's cost if it has no limit. On All, it shows whichever weekly limit is closest to running out.

## Add the widget

Right-click the desktop, choose **Edit Widgets**, and search for Tally. It comes in small, medium and large, and always covers every tool. The widget updates while the app is running, so turn on **Open at login** in Tally's `•••` menu.

> [!NOTE]
> The widget hasn't been confirmed in the widget gallery with the downloaded, un-notarized app. If it doesn't show up for you, please [open an issue](https://github.com/Jynx-hub/tally-usage/issues) with your macOS version.

## How the cost is worked out

Each tool logs its sessions on your Mac. Tally adds up the tokens in every reply and multiplies them by the list prices from [Anthropic](https://platform.claude.com/docs/en/about-claude/pricing), [OpenAI](https://developers.openai.com/api/docs/pricing) and [Google](https://aistudio.google.com/docs/pricing), including cache reads and writes, fast mode and long-prompt rates.

- On a subscription, this is **not what you pay**. It's what the same usage would cost on the API.
- A reply that appears in several logs, such as after resuming or forking a session, is counted once. Codex subagents start with a copy of their parent's token counts, and Tally skips those too.
- Web search fees and US-only inference pricing aren't included.
- When OpenCode runs a model Tally has no price for, Tally uses the cost OpenCode recorded.
- Older versions of Copilot CLI only logged totals when a session closed, so that usage lands on the day it closed.
- Tally also reads `~/.config/claude` and any `~/.claude-*` or `~/.codex-*` folder, for people who keep several accounts. Costs are added together. Limits only make sense with one account per tool, because Tally shows a single reading for each.

### Change a price

Prices ship with the app in [`App/pricing.json`](App/pricing.json). If a new model isn't priced yet, Tally counts it as $0 and says so at the bottom of its window. To add or change a price, choose **Change prices…** from the `•••` menu. Prices are in US dollars per million tokens:

```json
{
  "models": {
    "claude-example-1": { "input": 4, "output": 20, "cacheRead": 0.2 }
  }
}
```

Your changes also apply to past days. Pull requests that update `pricing.json` are welcome.

## Privacy

Tally has no analytics, no account and no update check. It opens each tool's logs read-only and keeps token counts, model names, times, session IDs and project folder paths in `~/Library/Application Support/Tally`. It never stores your messages or code. The widget is sandboxed and can only read that one folder.

## Uninstall

1. In Tally's `•••` menu, turn off **Open at login**, then quit.
2. Delete `Tally.app` and `~/Library/Application Support/Tally`.
3. If you added Tally to your status line, take it back out of `~/.claude/settings.json`.

## Develop

```bash
xcodegen generate && open Tally.xcodeproj
xcodebuild test -project Tally.xcodeproj -scheme Tally -destination "platform=macOS"
```

| Path | What's there |
|---|---|
| `App/` | Scanner, SQLite history, prices, limits and the menu bar window |
| `App/Sources/` | One file per tool: where its logs are and how to read them |
| `Widget/` | The WidgetKit extension |
| `Shared/` | Data model, theme and layouts used by both |
| `Tests/` | Unit tests |
| `scripts/build.sh` | Builds the app, and can install or zip it |
| `scripts/verify.py` | Recomputes your daily Claude Code and Codex costs without the app's code and compares them |

**To add a tool:** add a case to `Shared/Tool.swift` and its logo to `Shared/Logos.xcassets`, write a source for it in `App/Sources/` and list it in `Sources.all`, then add its models to `App/pricing.json`. The tabs, menu bar and widget pick it up from there. Please include a test with a few lines from a real log.

Set `TALLY_DATA_DIR` to a throwaway folder when you run `Tally --scan-once` or `scripts/verify.py`, so your real history stays as it is.

`Tally --render-previews <folder> --sample` draws every screen to PNG files with made-up numbers. Add a list such as `claude,gemini` to choose the tools. `scripts/readme-images.sh` puts them on the MacBook at the top of this page.

## License

[MIT](LICENSE). The bundled font, [Schibsted Grotesk](https://github.com/schibsted/schibsted-grotesk), is under the [SIL Open Font License](Resources/Fonts/OFL.txt). [Zstandard](https://github.com/facebook/zstd), which reads Codex's compressed logs, is under the [BSD License](Resources/Licenses/zstd.txt). Where the logo files came from is in [logos.txt](Resources/Licenses/logos.txt).

Tally is an independent project and isn't affiliated with or endorsed by Anthropic, OpenAI, Google, GitHub or OpenCode. Their names and logos are their trademarks, and Tally only uses them to show which tool is which.
