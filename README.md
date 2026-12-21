<p align="center"><img src="Resources/Assets.xcassets/AppIcon.appiconset/icon_128@2x.png" width="112" alt=""></p>

<h1 align="center">Tally</h1>

<p align="center">See what your Claude Code usage would cost at API prices, and how much of your weekly limit is left.<br>A macOS menu bar app and desktop widget.</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/popover-expanded-dark.png">
    <img src="docs/popover-expanded-light.png" width="380" alt="Tally's menu bar window: today's cost, 5-hour and weekly limits, 30 days of bars, and one day split by model">
  </picture>
</p>

- **Cost:** today, this month and the last 30 days, at Anthropic's API list prices. Click a bar to split that day by model.
- **Limits:** your 5-hour and weekly limits, when they reset, and when you'll run out at your current pace.
- **History:** Claude Code deletes transcripts after 30 days by default. Tally keeps the token counts, so your history keeps growing.
- **Private:** Tally makes no network requests. It reads files already on your Mac.

## Install

You need macOS 14 or later and Claude Code.

### Download

1. Get `Tally.zip` from the [latest release](https://github.com/Jynx-hub/tally-usage/releases/latest) and unzip it.
2. Move `Tally.app` to your Applications folder and open it.
3. macOS will say it can't verify the app, because Tally isn't notarized by Apple. Open **System Settings → Privacy & Security**, scroll down, and click **Open Anyway**. You only do this once per version.

Tally then appears in your menu bar. The first scan reads your whole Claude Code history, which can take a minute if it's large.

### Build it yourself

This skips the macOS warning and needs no Apple developer account. You need [Xcode](https://apps.apple.com/app/xcode/id497799835) 26 or later and [Homebrew](https://brew.sh).

```bash
brew install xcodegen
git clone https://github.com/Jynx-hub/tally-usage.git
cd tally-usage
scripts/build.sh --install
```

## Show your weekly limit

Claude Code only shares your limits with its [status line](https://code.claude.com/docs/en/statusline), so Tally has to be part of it. Limits are available on Claude subscriptions such as Pro and Max, not with API key billing. Without them, the menu bar shows today's cost instead.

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

If it's a line of shell rather than a script, put it in single quotes after the `--`, or save it as a script first.

Limits show up within a minute of Claude's next reply in a terminal session. If you use [T3 Code](https://t3.codes), Tally also reads limits from its logs, with no setup.

## Add the widget

Right-click the desktop, choose **Edit Widgets**, and search for Tally. It comes in small, medium and large. The widget updates while the app is running, so turn on **Open at login** in Tally's `•••` menu.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/widget-medium-dark.png">
    <img src="docs/widget-medium-light.png" width="412" alt="The medium widget: today's cost, month and 30-day totals, two weeks of bars and the weekly limit">
  </picture>
</p>

> [!NOTE]
> The widget hasn't been confirmed in the widget gallery with the downloaded, un-notarized app. If it doesn't show up for you, please [open an issue](https://github.com/Jynx-hub/tally-usage/issues) with your macOS version.

## How the cost is worked out

Claude Code writes a transcript of every session to `~/.claude/projects`. Tally adds up the tokens in each reply and multiplies them by [Anthropic's list prices](https://platform.claude.com/docs/en/about-claude/pricing), including cache reads, both kinds of cache write, fast mode and long-prompt rates.

- On a subscription, this is **not what you pay**. It's what the same usage would cost on the API.
- A reply that appears in several transcripts, such as after resuming a session, is counted once.
- Web search fees and US-only inference pricing aren't included.
- Tally also reads `~/.config/claude` and any `~/.claude-*` folder, for people who use `CLAUDE_CONFIG_DIR` to keep several accounts. Costs are added together. Limits only make sense with one account, because Tally shows a single reading for each.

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

Tally has no analytics, no account and no update check. It keeps token counts, model names, times, session IDs and project folder paths in `~/Library/Application Support/Tally`. It never stores your messages or code. The widget is sandboxed and can only read that one folder.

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
| `App/` | Transcript scanner, SQLite history, prices, limits and the menu bar window |
| `Widget/` | The WidgetKit extension |
| `Shared/` | Data model, theme and layouts used by both |
| `Tests/` | Unit tests |
| `scripts/build.sh` | Builds the app, and can install or zip it |
| `scripts/verify.py` | Recomputes your daily costs without the app's code and compares them |

`Tally --render-previews <folder> --sample` draws every screen to PNG files with made-up numbers. The images above come from it.

## License

[MIT](LICENSE). The bundled font, [Schibsted Grotesk](https://github.com/schibsted/schibsted-grotesk), is under the [SIL Open Font License](Resources/Fonts/OFL.txt).

Tally is an independent project and isn't affiliated with or endorsed by Anthropic. Claude is a trademark of Anthropic.
