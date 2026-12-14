# Slate

A minimal, native macOS reader by **AltSlate** — built solely for reading code, HTML, and Markdown, with live Preview mode, Git Diff, and Day/Night mode. Nothing else.

## What it does

- **Code, HTML & Markdown reader** — Zero-dependency native Swift + AppKit (`NSTextView` with non-contiguous layout + viewport-only single-pass syntax highlighting for instant loading on large files).
- **Preview mode** — Live rendered Markdown (GFM tables, task lists, alerts, syntax-highlighted fenced blocks, relative local images) and live local HTML preview with zero temp files and automatic reload on disk changes.
- **Git Diff** — Virtualized 120fps Unified and Side-by-Side (Split) diff views with intraline character highlights, hunk navigation, and Working Tree / Staged / Last Commit scopes.
- **Day & Night mode** — Instant toggle (`⇧⌘D`) calibrated for long reading sessions.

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

## Build & Install

```zsh
# Run tests
swift test

# Build release app bundle (build/Slate.app)
./scripts/bundle.sh

# Install /Applications/Slate.app and ~/.local/bin/slate CLI
./scripts/install.sh
```
