#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

./scripts/bundle.sh
rm -rf /Applications/Slate.app
cp -R build/Slate.app /Applications/Slate.app
echo "Installed /Applications/Slate.app"

BIN_DIR="$HOME/.local/bin"
mkdir -p "$BIN_DIR"
cat > "$BIN_DIR/slate" <<'CLI'
#!/bin/zsh
set -euo pipefail
TARGET="${1:-.}"
if [[ -e "$TARGET" ]]; then
  ABS="$(cd "$(dirname "$TARGET")" && pwd)/$(basename "$TARGET")"
  open -na /Applications/Slate.app --args "$ABS"
else
  open -na /Applications/Slate.app
fi
CLI
chmod +x "$BIN_DIR/slate"
echo "Installed CLI launcher at $BIN_DIR/slate"
