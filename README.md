<div align="center">
  <img src="docs/icon.svg" width="76" alt="Slate icon" />
  <h1>Slate</h1>
  <p><strong>A minimal, high-performance native macOS reader by AltSlate Labs.</strong><br/>Only for reading code, HTML, and Markdown — with live Preview, Git Diff, and Day/Night mode. Nothing else.</p>

  <p>
    <a href="https://altslate-labs.github.io/slate/"><img src="https://img.shields.io/badge/site-altslate--labs.github.io%2Fslate-0A0A0A?style=flat-square&labelColor=FFFFFF" alt="GitHub Pages" /></a>
    <a href="https://github.com/AltSlate-Labs/slate/releases/tag/v0.1.0-beta.1"><img src="https://img.shields.io/badge/beta-v0.1.0--beta.1-0A0A0A?style=flat-square&labelColor=F5F5F5" alt="Beta Release" /></a>
    <a href="https://github.com/AltSlate-Labs"><img src="https://img.shields.io/badge/by-AltSlate%20Labs-0A0A0A?style=flat-square&labelColor=F5F5F5" alt="AltSlate Labs" /></a>
    <img src="https://img.shields.io/badge/platform-macOS%2014%2B-0A0A0A?style=flat-square&labelColor=F5F5F5&logo=apple&logoColor=0A0A0A" alt="macOS 14+" />
    <img src="https://img.shields.io/badge/Swift%206-0%20deps-0A0A0A?style=flat-square&labelColor=F5F5F5" alt="Swift 6 Zero Dependencies" />
    <a href="./LICENSE"><img src="https://img.shields.io/badge/license-MIT-0A0A0A?style=flat-square&labelColor=F5F5F5" alt="MIT License" /></a>
  </p>
</div>

---

## What it does

- **Code, HTML & Markdown reader (`⌘1`)** — Zero-dependency native Swift 6 + AppKit + CoreText virtualized reader (`NSTableView` + lazy per-line `CTLine` + `CTFontDrawGlyphs` line numbers). Opens 50,000-line files via zero-copy `mmap` in **~5.5 ms**.
- **Preview mode (`⌘2`)** — Live rendered Markdown (GFM tables, task lists, alerts, syntax-highlighted fenced blocks, relative local images) and direct local HTML preview via `WKWebView` with zero temp files and automatic reload on disk changes.
- **Git Diff (`⌘3`)** — Virtualized 120fps Unified and Side-by-Side (Split) diff views with sticky gutters, intraline character highlights, hunk navigation, and Working Tree / Staged / Last Commit scopes.
- **Day & Night mode (`⇧⌘D`)** — Instant toggle calibrated for long reading sessions across code, diff, chrome, and preview.

## Performance

| Operation | Measured (Release) |
| :--- | :--- |
| 50,000-line `mmap` newline index + chunk states + first viewport | **5.47 ms** |
| 50,000-line case-insensitive `FastTextSearch` | **2.0 ms** |
| External Swift dependencies | **0** |

Key engine choices: zero-copy `Data(contentsOf:options: .mappedIfSafe)`, 8-byte SWAR newline scanning, 128-line state-checkpointed UTF-8 syntax lexer with zero-allocation FNV-1a keyword hashing, lazy per-line CoreText `CTLine` caching, and POSIX `readdir` lazy directory loading.

## Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `⌘O` | Open file or folder |
| `⌘P` | Quick Open file switcher (`:line` to jump) |
| `⌘L` | Go to line |
| `⌘1` / `⌘2` / `⌘3` | Source / Preview / Git Diff |
| `⇧⌘D` | Toggle Day / Night mode |
| `⌘B` | Toggle sidebar (drag edge to resize) |
| `⌘F` | Find in file |
| `⌘[` / `⌘]` | Back / Forward file history |
| `⌥Z` | Toggle word wrap |
| `⌘↑` / `⌘↓` | Previous / Next diff hunk |
| `⌥⌘↑` / `⌥⌘↓` | Previous / Next changed file |
| `⇧⌘C` | Copy relative file path |
| `⌘+` / `⌘-` / `⌘0` | Zoom font size |

## Install (Beta DMG)

Universal binary (Apple Silicon + Intel, macOS 14+):

```zsh
curl -fsSL https://raw.githubusercontent.com/AltSlate-Labs/slate/main/scripts/get-slate.sh | sh
```

Or download [`Slate-0.1.0-beta.1.dmg`](https://github.com/AltSlate-Labs/slate/releases/download/v0.1.0-beta.1/Slate-0.1.0-beta.1.dmg) directly from [Releases](https://github.com/AltSlate-Labs/slate/releases/tag/v0.1.0-beta.1), drag **Slate.app** into **Applications**, and clear the ad-hoc beta quarantine attribute on first launch:

```zsh
xattr -cr /Applications/Slate.app
```

## Build from Source

Requires macOS 14+ and Xcode Command Line Tools (`swift` 6.0+).

```zsh
# Run tests
swift test -c release

# Build release app bundle (build/Slate.app)
./scripts/bundle.sh

# Build universal signed DMG (dist/Slate-<version>.dmg)
UNIVERSAL=1 ./scripts/bundle.sh && ./scripts/make-dmg.sh

# Install /Applications/Slate.app and ~/.local/bin/slate CLI
./scripts/install.sh
```

## License

[MIT](./LICENSE) © 2026 AltSlate Labs
