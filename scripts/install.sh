#!/bin/bash
set -euo pipefail

CONFIGURE_TOUCHBAR=0
for arg in "$@"; do
  case "$arg" in
    --configure-touchbar) CONFIGURE_TOUCHBAR=1 ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT/scripts/build.sh"

DEST_DIR="/Applications"
if [ ! -w "$DEST_DIR" ]; then
  DEST_DIR="$HOME/Applications"
  mkdir -p "$DEST_DIR"
fi
DEST_APP="$DEST_DIR/TouchBarCanvas.app"

pkill -x TouchBarCanvas 2>/dev/null || true
for _ in $(seq 1 20); do
  pgrep -x TouchBarCanvas >/dev/null 2>&1 || break
  sleep 0.1
done

rm -rf "$DEST_APP"
cp -R "$ROOT/build/TouchBarCanvas.app" "$DEST_APP"
echo "Installed: $DEST_APP"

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
