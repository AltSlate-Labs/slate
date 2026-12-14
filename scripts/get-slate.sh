#!/bin/sh
# Installs or updates Slate from the latest GitHub release (including beta pre-releases):
#
#   curl -fsSL https://raw.githubusercontent.com/AltSlate-Labs/slate/main/scripts/get-slate.sh | sh
#
# Downloads the release DMG and its .sha256, verifies the checksum, clears the quarantine flag,
# copies Slate.app to /Applications (or ~/Applications), installs ~/.local/bin/slate, and launches it.
#   SLATE_VERSION=v0.1.0-beta.1  install a specific release tag
#   SLATE_DEST=~/Applications    install somewhere else
set -eu

REPO="${SLATE_REPO:-AltSlate-Labs/slate}"
DEST="${SLATE_DEST:-/Applications}"

TMP="$(mktemp -d)"
MNT="$TMP/mnt"
cleanup() { hdiutil detach -quiet "$MNT" 2>/dev/null || true; rm -rf "$TMP"; }
trap cleanup EXIT

fetch_release_json() {
  if [ -n "${SLATE_VERSION:-}" ]; then
    curl -fsSL -H "Accept: application/vnd.github+json" \
      "https://api.github.com/repos/$REPO/releases/tags/$SLATE_VERSION"
    return
  fi
  if out="$(curl -fsSL -H "Accept: application/vnd.github+json" \
    "https://api.github.com/repos/$REPO/releases/latest" 2>/dev/null)"; then
    printf '%s' "$out"
    return
  fi
  # Fall back to the newest pre-release when no stable release is published yet.
  curl -fsSL -H "Accept: application/vnd.github+json" \
    "https://api.github.com/repos/$REPO/releases?per_page=1"
}

json="$(fetch_release_json)" \
  || { echo "Could not read release information from GitHub for $REPO." >&2; exit 1; }
tag="$(printf '%s' "$json" | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -1)"
[ -n "$tag" ] || { echo "No release found for $REPO." >&2; exit 1; }

asset_url() {
  printf '%s' "$json" | tr ',' '\n' | awk -v suffix="$1" '
    /"browser_download_url": *"/ {
      u=$0; sub(/.*"browser_download_url": *"/, "", u); sub(/".*/, "", u)
      if (length(u) >= length(suffix) && substr(u, length(u) - length(suffix) + 1) == suffix) {
        print u; exit
      }
    }
  '
}

dmg_url="$(asset_url .dmg)"
[ -n "$dmg_url" ] || { echo "Release $tag has no .dmg attached." >&2; exit 1; }
sum_url="$(asset_url .dmg.sha256)"
name="$(basename "$dmg_url")"

echo "Downloading Slate ${tag}..."
curl -fsSL -o "$TMP/$name" "$dmg_url"
if [ -n "$sum_url" ]; then
  curl -fsSL -o "$TMP/$name.sha256" "$sum_url"
  (cd "$TMP" && shasum -a 256 -c "$name.sha256" >/dev/null) \
    || { echo "Checksum mismatch; aborting install." >&2; exit 1; }
else
  echo "warning: release has no .sha256 file; checksum not verified" >&2
fi

xattr -d com.apple.quarantine "$TMP/$name" 2>/dev/null || true
mkdir -p "$MNT"
hdiutil attach -quiet -nobrowse -readonly -noautoopen -mountpoint "$MNT" "$TMP/$name"
app="$(find "$MNT" -maxdepth 1 -name '*.app' | head -1)"
[ -n "$app" ] || { echo "The disk image contains no app." >&2; exit 1; }
appname="$(basename "$app")"

if [ ! -w "$DEST" ]; then DEST="$HOME/Applications"; mkdir -p "$DEST"; fi
if pkill -x "${appname%.app}" 2>/dev/null; then sleep 1; fi
rm -rf "$DEST/$appname"
ditto "$app" "$DEST/$appname"
xattr -dr com.apple.quarantine "$DEST/$appname" 2>/dev/null || true
hdiutil detach -quiet "$MNT"

mkdir -p "$HOME/.local/bin"
cat > "$HOME/.local/bin/slate" <<EOF
#!/bin/sh
exec open -a "$DEST/$appname" "\$@"
EOF
chmod +x "$HOME/.local/bin/slate"

open "$DEST/$appname"
echo "Installed $DEST/$appname ($tag) and $HOME/.local/bin/slate"
