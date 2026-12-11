#!/bin/bash
set -euo pipefail

CONFIGURE_TOUCHBAR=0
INSTALL_CLI=0
UNIVERSAL=0
for arg in "$@"; do
  case "$arg" in
    --configure-touchbar) CONFIGURE_TOUCHBAR=1 ;;
    --install-cli) INSTALL_CLI=1 ;;
    --universal) UNIVERSAL=1 ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ "$UNIVERSAL" -eq 1 ]; then
  "$ROOT/scripts/build.sh" --universal
else
  "$ROOT/scripts/build.sh"
fi

DEST_DIR="/Applications"
if [ ! -w "$DEST_DIR" ]; then
  DEST_DIR="$HOME/Applications"
  mkdir -p "$DEST_DIR"
fi
DEST_APP="$DEST_DIR/Ribbon.app"

pkill -x Ribbon 2>/dev/null || true
pkill -x TouchBarCanvas 2>/dev/null || true
for _ in $(seq 1 20); do
  pgrep -x Ribbon >/dev/null 2>&1 || break
  sleep 0.1
done

rm -rf "$DEST_APP"
cp -R "$ROOT/build/Ribbon.app" "$DEST_APP"
echo "Installed: $DEST_APP"

CLI_SRC="$DEST_APP/Contents/MacOS/ribbon-cli"
CLI_BIN_DIR="/usr/local/bin"
if [ ! -w "$CLI_BIN_DIR" ]; then
  CLI_BIN_DIR="$HOME/.local/bin"
fi
CLI_LINK="$CLI_BIN_DIR/ribbon"

SHOULD_LINK_CLI=$INSTALL_CLI
if [ "$SHOULD_LINK_CLI" -eq 0 ] && [ -t 0 ]; then
  printf "Symlink 'ribbon' CLI to %s? [y/N] " "$CLI_LINK"
  read -r REPLY
  case "$REPLY" in
    [yY]|[yY][eE][sS]) SHOULD_LINK_CLI=1 ;;
  esac
fi
if [ "$SHOULD_LINK_CLI" -eq 1 ]; then
  mkdir -p "$CLI_BIN_DIR"
  ln -sf "$CLI_SRC" "$CLI_LINK"
  echo "Linked CLI: $CLI_LINK -> $CLI_SRC"
  case ":$PATH:" in
    *":$CLI_BIN_DIR:"*) ;;
    *) echo "Note: $CLI_BIN_DIR is not on your PATH. Add it to your shell profile to run 'ribbon' directly." ;;
  esac
else
  echo "Tip: symlink the CLI anytime with: ln -sf \"$CLI_SRC\" \"$CLI_LINK\""
fi

CURRENT_MODE="$(defaults read com.apple.touchbar.agent PresentationModeGlobal 2>/dev/null || true)"
if [ "$CURRENT_MODE" != "appWithControlStrip" ] && [ "$CURRENT_MODE" != "fullControlStrip" ]; then
  SHOULD_APPLY=$CONFIGURE_TOUCHBAR
  if [ "$SHOULD_APPLY" -eq 0 ] && [ -t 0 ]; then
    printf "macOS Touch Bar mode is '%s' (Control Strip hidden). Enable App Controls + Control Strip so Native/Quit restore a visible bar? [y/N] " "${CURRENT_MODE:-unset}"
    read -r REPLY
    case "$REPLY" in
      [yY]|[yY][eE][sS]) SHOULD_APPLY=1 ;;
    esac
  fi
  if [ "$SHOULD_APPLY" -eq 1 ]; then
    defaults write com.apple.touchbar.agent PresentationModeGlobal appWithControlStrip
    killall ControlStrip 2>/dev/null || true
    echo "Configured macOS Touch Bar: PresentationModeGlobal = appWithControlStrip"
  fi
fi

open "$DEST_APP"
