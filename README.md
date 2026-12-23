# Tokenring

A Mac menu bar app that shows how close you are to your Claude Code and Codex usage limits.

**Status: in development.** There is no ready-made download yet, so you build it from source.

<img src="docs/04-menu-bar.webp" width="360" alt="Menu bar item with one ring and percentage per tool">

| Dark | Light |
|---|---|
| <img src="docs/02-popover-dark.webp" width="340" alt="Tokenring panel in dark mode"> | <img src="docs/03-popover-light.webp" width="340" alt="Tokenring panel in light mode"> |

The numbers in the screenshots are demo data.

## What it shows

- One ring and percentage per tool in the menu bar
- The 5-hour limit and the weekly limit, with reset times
- Tokens and responses today, with a chart of the last 24 hours
- A clear note when the numbers are old

You can show Claude Code, Codex, or both.

## Install

You need macOS 14 or later and the Xcode Command Line Tools with Swift 6.

```bash
git clone https://github.com/osambt2/tokenring.git
cd tokenring
scripts/build-app.sh --install
```

This builds the app, copies it to `/Applications` and opens it. To see Claude limits too, open Settings in the panel and turn on "Fetch 5-hour and weekly limits". Read [Privacy](#privacy) first.

## Privacy

- Token counts come from the log files that Claude Code and Codex already keep on your Mac. Nothing from those logs is sent anywhere.
- Codex limits also come from its local logs.
- Claude limits are not in the logs, so **they are off until you turn them on in Settings**. When on, Tokenring reads Claude Code's saved login from the Keychain and calls Anthropic's usage endpoint every 3 minutes. It never changes or refreshes that login.
- **That endpoint is unofficial.** It can change or stop working at any time, and using it from another app may not fit Anthropic's terms.

## Code

| Folder | Contents |
|---|---|
| `Sources/TokenringCore` | Log parsers, usage ledger, folder watcher, limits client |
| `Sources/TokenringApp` | Menu bar item, panel and settings (SwiftUI and AppKit) |
| `Sources/tokenring-probe` | Command-line check of the parsers |
| `Tests` | Tests with made-up log samples |

Run the tests with `swift test`.

Tokenring is not affiliated with Anthropic or OpenAI.

## License

[MIT](LICENSE)
