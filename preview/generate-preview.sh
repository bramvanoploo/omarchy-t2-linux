#!/usr/bin/env bash
# Regenerates preview.png for the OmApple banner from preview/template.html.
#
#   ./preview/generate-preview.sh              # re-render using existing captures
#   ./preview/generate-preview.sh --capture    # re-capture both live screenshots (Wayland session required)
#   ./preview/generate-preview.sh --panel-only # re-capture just the Battery-tab panel
#   ./preview/generate-preview.sh --keys-only  # re-capture just the Keybindings tab
#
# The version pill in the banner is filled from manifest.json ({{VERSION}}).
#
# Both captures are change-isolated like OmaGuake's (see crop_diff.py): one
# screenshot with the panel closed, one with it open, then the bounding box of
# what changed is cropped. Only the panel changes between frames, so this
# follows whatever theme, monitor scale or panel geometry currently applies.
# Background windows are shunted to the special workspace around the frames
# (this Hyprland parses dispatch as Lua, hence the hl.dsp syntax).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
OUTPUT_FILE="$PROJECT_DIR/preview.png"
MANIFEST_FILE="$PROJECT_DIR/manifest.json"
PANEL_CAPTURE="$SCRIPT_DIR/panel_capture.png"
KEYS_CAPTURE="$SCRIPT_DIR/keys_capture.png"
PLUGIN_ID=$(python3 -c "import json; print(json.load(open('$MANIFEST_FILE'))['id'])")
VERSION=$(python3 -c "import json; print(json.load(open('$MANIFEST_FILE'))['version'])")
echo "==> OmApple v$VERSION preview banner"

MODE="render"
case "${1:-}" in
  --capture)    MODE="capture" ;;
  --panel-only) MODE="panel" ;;
  --keys-only)  MODE="keys" ;;
  "")           ;;
  *) echo "usage: $0 [--capture | --panel-only | --keys-only]" >&2; exit 1 ;;
esac

if [[ "$MODE" != "render" ]]; then
  command -v grim >/dev/null || { echo "grim is required to capture" >&2; exit 1; }
  command -v hyprctl >/dev/null || { echo "hyprctl is required to clear the desktop" >&2; exit 1; }
  python3 -c "import PIL" >/dev/null 2>&1 || { echo "python3 Pillow is required to crop" >&2; exit 1; }

  # The running quickshell instance serving the omarchy shell config.
  QSID=$(quickshell list --all | awk '/^Instance/ {gsub(":","",$2); print $2}' | head -1)
  [[ -n "$QSID" ]] || { echo "no running quickshell instance found" >&2; exit 1; }
  IPC=(quickshell ipc --id "$QSID" call "$PLUGIN_ID")

  FRAMES="$(mktemp -d /tmp/omapple-preview-frames.XXXXXX)"
  # KEEP_FRAMES=1 leaves the before/after screenshots behind for debugging the
  # crop when detection misbehaves (frames are ~12 MB each, clean them yourself).
  cleanup_frames() { [[ "${KEEP_FRAMES:-0}" == "1" ]] || rm -rf "$FRAMES"; }
  trap 'cleanup_frames' EXIT

  # Shunt background windows away, capture one closed/open frame pair and
  # crop the panel out of it. Args: OUT FILENAME TAB_INDEX THRESHOLD IPC_CMDS...
  capture_tab() {
    local out="$1" name="$2" tab="$3" threshold="$4"; shift 4
    "${IPC[@]}" close >/dev/null 2>&1 || true
    sleep 0.8
    hyprctl dispatch "hl.dsp.workspace.toggle_special()" >/dev/null
    sleep 1.2
    grim "$FRAMES/${name}_before.png"
    "${IPC[@]}" selectTab "$tab" >/dev/null
    "${IPC[@]}" open >/dev/null
    for cmd in "$@"; do "${IPC[@]}" $cmd >/dev/null; done
    # 2.0 s covers the --keys status re-fetch (async Process) on the
    # keybindings tab; the panel's own fade is 250 ms.
    sleep 2.0
    grim "$FRAMES/${name}_after.png"
    "${IPC[@]}" close >/dev/null 2>&1 || true
    hyprctl dispatch "hl.dsp.workspace.toggle_special()" >/dev/null
    sleep 0.5
    # dilate 15 (not the 61 default): the panel is one dense block here, and
    # a smaller bridge keeps a stray cursor below the card from joining the
    # region. floor-pad 340 device px: this theme's bar is a floating island
    # taller than the reserved area, so its overhang would pin the crop to
    # the work-area top. Both values are tuned for this machine's scale 2 -
    # re-check with KEEP_FRAMES=1 if captures land on another display.
    python3 "$SCRIPT_DIR/crop_diff.py" "$FRAMES/${name}_before.png" \
      "$FRAMES/${name}_after.png" "$out" --threshold "$threshold" \
      --dilate 15 --floor-pad 340
  }
fi

if [[ "$MODE" == "capture" || "$MODE" == "panel" ]]; then
  echo "==> Capturing Battery-tab panel"
  capture_tab "$PANEL_CAPTURE" panel 0 12
fi

if [[ "$MODE" == "capture" || "$MODE" == "keys" ]]; then
  echo "==> Capturing Keybindings tab"
  # refresh re-fetches status with --keys (the keybinding map is only
  # included for the keybindings tab), so it needs an extra settle beat.
  capture_tab "$KEYS_CAPTURE" keys 2 20 refresh
fi

[[ -f "$PANEL_CAPTURE" ]] || { echo "missing $PANEL_CAPTURE (run with --capture)" >&2; exit 1; }
[[ -f "$KEYS_CAPTURE" ]] || { echo "missing $KEYS_CAPTURE (run with --capture)" >&2; exit 1; }

echo "==> Rendering $OUTPUT_FILE"
TMP_HTML="$SCRIPT_DIR/_render.html"
sed "s/{{VERSION}}/$VERSION/g" "$SCRIPT_DIR/template.html" > "$TMP_HTML"
chromium --headless=new --no-sandbox --disable-gpu --hide-scrollbars \
  --force-device-scale-factor=1 --window-size=1920,1080 \
  --screenshot="$OUTPUT_FILE" "file://$TMP_HTML" >/dev/null 2>&1
rm -f "$TMP_HTML"
echo "==> Done: $OUTPUT_FILE"
