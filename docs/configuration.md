# Configuration Reference

Ribbon is driven by a typed JSON configuration file that hot-reloads live on save. You can edit it directly in any editor or through the built-in **Settings…** window from the menu bar icon.

See [config/default-config.json](../config/default-config.json) for the full canonical default layout.

---

## File Location & Hot Reload

* **Default path:** `~/.config/ribbon/config.json`
* **Override:** Set the `RIBBON_CONFIG` environment variable (useful for testing or alternate profiles).
* **First launch:** If the file does not exist, Ribbon creates `~/.config/ribbon/` and copies the bundled `default-config.json` verbatim.
* **Hot reload:** Ribbon watches the resolved parent directory of `config.json` (supporting atomic save-and-rename editors and symlinked dotfiles), debounces changes by `150ms`, and compares raw bytes before re-applying.
* **Safe failure:** If you save malformed JSON, Ribbon logs the `DecodingError` to `stderr`, keeps the last valid configuration running, and displays a warning dot on the menu bar icon with details in the menu. Semantic validation also flags empty/duplicate states, missing `defaultState`, unknown rule/peek/button targets, unrecognized modifiers, and invalid keycodes.

---

## Top-Level Schema (v1)

| Key | Type | Description |
|---|---|---|
| `version` | `Int` | Schema version (`1`). |
| `defaultState` | `String` | Fallback state ID when no higher-priority layer is active (e.g. `"main"`). |
| `manualOverrideMode` | `"untilAppChange"` \| `"sticky"` | Whether a manual state selection clears on app switch (default `"untilAppChange"`). |
| `pixelShift` | `Object` | OLED burn-in protection: `{ "enabled": Bool, "intervalSeconds": Double }`. |
| `idleDim` | `Object` | Idle OLED dimming: `{ "enabled": Bool, "timeoutSeconds": Double, "dimAlpha": Double }`. |
| `theme` | `Object` | Layout & visual tokens: `{ "pillHeight", "cornerRadius", "foregroundAlpha", "pillBackgroundAlpha", "iconSize", "minButtonWidth", "itemSpacing" }`. |
| `triggers` | `Object` | Dynamic context-switching rules (`appRules` and `modifierPeeks`). |
| `states` | `[StateConfig]` | Ordered list of Touch Bar states. |

### `triggers`

* **`appRules`**: `[{ "bundleId"?: String, "appName"?: String, "state": String }]`
  * `bundleId` supports a trailing `*` prefix match (e.g. `"com.jetbrains.*"`).
  * `appName` is case-insensitive.
  * You can also toggle per-app native passthrough from the menu bar (**Use Native Touch Bar for \<App\>**).
* **`modifierPeeks`**: `[{ "modifier": "option" \| "control" \| "command" \| "shift" \| "fn", "state": String }]`
  * Shows `state` while holding the configured modifier alone (`120ms` debounce; cancelled if a chorded key is pressed).

### `states`

Each entry in `states` has:

* `id`: `String` — Unique state identifier referenced by `defaultState`, `triggers`, `stateButton`, and CLI/IPC commands.
* `name`: `String` — Human-readable label shown in the menu bar and Settings UI.
* `native` *(optional)*: `Bool` — When `true`, dismisses Ribbon's custom Touch Bar so macOS shows the native Touch Bar, while keeping Ribbon's Control Strip tray icon visible for one-tap return.
* `items` *(optional)*: `[ItemConfig]` — Ordered list of widgets rendered left-to-right.

### `ItemConfig`

Shared layout and gesture fields sit at the top level of each item; widget-specific settings go under `options`:

```json
{
  "type": "button",
  "id": "optional-id",
  "width": 60,
  "color": "#00C7BE",
  "background": "#FFFFFF18",
  "options": {},
  "onTap": { "action": "switchState", "state": "controls" },
  "onLongPress": { "action": "toggleNative" }
}
```

* `color` and `background` accept `"#RRGGBB"`, `"#RRGGBBAA"`, or named colors (`"teal"`, `"red"`, `"orange"`, `"green"`, `"white"`, etc.).
* Special token `"type": "flexibleSpace"` inserts an expanding spacer directly into the Touch Bar stack.
* Unknown `type` values render a muted `?<type>` pill instead of failing to load.

---

## Built-In Widgets

| `type` | Visuals / Behavior | Key `options` |
|---|---|---|
| `esc` | Compact `"esc"` pill sending `kVK_Escape` | `label`, `minWidth` |
| `volume` | `expand` (inline expanding slider), `pill` (scrub pill with `fill`/`line` gauge), `bar` (always-visible slider) | `style`, `expandedWidth`, `fillStyle`, `showBar`, `showPercent`, `barWidth`, `tapAction` (`"mute"`), `iconSize` |
| `brightness` | Same 3 styles (`expand`, `pill`, `bar`) for built-in display brightness | `style`, `expandedWidth`, `fillStyle`, `showBar`, `showPercent`, `barWidth`, `tapAction` (`"toggle"`), `iconSize` |
| `kbBrightness` | Same 3 styles (`expand`, `pill`, `bar`) for keyboard backlight | Same as `brightness` |
| `audioOutput` | Event-driven OLED pill showing active CoreAudio output icon + name; tap cycles outputs, long-press opens Sound Settings | `showName`, `shortName`, `maxWidth`, `exclude`, `iconSize` |
| `micMute` | Event-driven hardware mic mute toggle with red muted state; long-press opens Sound Settings | `showLabel`, `mutedColor`, `activeColor`, `iconSize`, `minWidth` |
| `media` | `grouped` (unified 3-segment capsule), `full` (3 separate pills), or default compact play/pause + swipe | `style`, `segmentWidth`, `iconSize` |
| `nowPlaying` | Live track/artist pill; tap play/pause, swipe right/left for next/prev, long-press activates player app | `showArtist`, `maxWidth`, `hideWhenIdle`, `placeholder`, `iconSize` |
| `clock` | Monospaced clock aligned to minute boundaries (1s when seconds are shown) | `format` (default `"HH:mm"`), `fontSize` |
| `battery` | Dynamic SF Symbol + `%`, color-coded charging/low, event-driven IOKit updates, cleanly detaches when hidden | `onlyOnBattery`, `hideWhenFull` |
| `pomodoro` | Stateful focus timer pill with optional 2pt progress bar; tap start/pause, long-press reset | `workMinutes`, `shortBreakMinutes`, `longBreakMinutes`, `sessionsBeforeLongBreak`, `playSound`, `showProgressBar`, `iconSize` |
| `appDock` | Event-driven horizontal dock of running MRU and/or pinned macOS app icons with active highlight & running dots | `mode` (`"running"` \| `"pinned"` \| `"pinnedAndRunning"`), `apps`, `excludeBundleIds`, `maxApps`, `iconSize`, `showRunningIndicator`, `toggleHideOnActive` |
| `button` | Pill with SF Symbol and/or text | `label`, `symbol`, `minWidth`, `iconSize` |
| `stateButton` | Pill highlighted when `target` state is active | `label`, `symbol`, `target`, `minWidth`, `iconSize` |
| `label` | Static text/symbol display | `text`, `symbol`, `fontSize` |
| `spacer` | Fixed-width empty view | `width` (default `12`) |
| `telemetry` (`meter`) | File-watched, command-polled, or IPC-pushed JSON status/gauge pill (single or multi-segment, staleness dimming + `~`, `autoColor`) | `source` (`"file"` \| `"command"` \| `"ipc"`), `path`, `command`, `key`, `intervalSeconds`, `timeoutSeconds`, `staleAfterSeconds`, `placeholder`, `barWidth`, `autoColor` |

---

## Actions (`onTap` / `onLongPress`)

Any widget that does not claim config gestures itself is automatically wrapped with gesture disambiguation and subtle tactile touch-down feedback when `onTap` or `onLongPress` is configured.

| `action` | Parameters | Behavior |
|---|---|---|
| `switchState` | `state: String` | Selects `state` as the manual override. |
| `toggleNative` | — | Toggles between the `native` state and the previous custom state. |
| `keystroke` | `keyCode: Int`, `modifiers?: [String]` | Posts a synthetic `CGEvent` keyDown + keyUp (requires Accessibility permission). |
| `mediaKey` | `key: String` | Posts an NX media key (`play`, `next`, `prev`, `mute`, `volUp`, `volDown`, `brightUp`, `brightDown`, `kbBrightUp`, `kbBrightDown`). |
| `launchApp` | `app: String` | Opens `/path/to/App.app` (with `Apps.app` → `Launchpad.app` fallback) or bundle identifier via `NSWorkspace`. |
| `openURL` | `url: String` | Opens a URL via `NSWorkspace.shared.open`. |
| `shell` | `command: String` | Runs `/bin/zsh -lc <command>` asynchronously on a background queue. |
| `lockScreen` | — | Calls `SACLockScreenImmediate` (`login.framework`), falling back to `Ctrl+Cmd+Q`. |
| `reloadConfig` | — | Forces an immediate reload of `config.json`. |

---

## Telemetry Payload JSON Schema

Widgets of type `telemetry` (alias `meter`) consume JSON payloads from a watched file (`"source": "file"`), a polled command (`"source": "command"`), or live IPC pushes (`"source": "ipc"`).

### Single-Metric Payload

```json
{
  "symbol": "sparkles",
  "title": "Claude",
  "label": "5h",
  "value": "82%",
  "progress": 0.82,
  "detail": "resets 2h",
  "color": "teal",
  "updatedAt": 1735689600,
  "staleAfterSeconds": 900
}
```

### Multi-Segment Payload

```json
{
  "symbol": "sparkles",
  "segments": [
    { "label": "5h", "value": "82%", "progress": 0.82 },
    { "label": "7d", "value": "64%", "progress": 0.64, "color": "orange" }
  ]
}
```

All fields are optional:
* `progress`: `0.0` to `1.0` gauge fill.
* `updatedAt`: Unix timestamp in seconds; when older than `staleAfterSeconds` (from payload or widget options), the tile dims and prefixes `~`.
* `autoColor` (widget option): `"remaining"` (green → orange → red as `progress` drops) or `"usage"` (green → orange → red as `progress` rises).

See [examples/](../examples) for ready-to-use telemetry scripts (`git-status.sh`, `system-stats.sh`, `disk-free.sh`, `mock-ai-usage.sh`, `claude-code-hook.sh`) and [ipc-and-cli.md](ipc-and-cli.md) for live push integrations.
