# TouchBar Canvas

Config-driven Touch Bar replacement for macOS.

Requires macOS 13+ on an Apple Silicon or Intel Touch Bar MacBook Pro (2016–2019 Intel models without a physical Esc key can add an `esc` widget). Building from source requires Swift 6+ (Xcode 16+ / Command Line Tools 16+).

## Build & Install

```bash
./scripts/build.sh                 # build build/TouchBarCanvas.app and tbc
./scripts/build.sh --universal     # build universal arm64 + x86_64 bundle
./scripts/run.sh                   # build and launch
./scripts/install.sh --install-cli # install to /Applications and symlink tbc
./scripts/test.sh                  # run unit tests
```

Add `--configure-touchbar` to `install.sh` if the Control Strip tray icon isn't visible. If you use [`just`](https://github.com/casey/just), equivalent recipes (`just build`, `just install`, `just run`, `just test`, `just clean`) are defined in [justfile](justfile).

## Config

Config lives at `~/.config/touchbar-canvas/config.json` (override with `TBC_CONFIG`) and hot-reloads on save. Edit it directly or via **Settings…** from the menu bar icon.

Default layout: [config/default-config.json](config/default-config.json).

## `tbc` CLI & Examples

```bash
tbc status
tbc state controls      # 'auto' clears manual override
tbc toggle-native
tbc push claude --symbol sparkles --label 5h --value 82% --progress 0.82
tbc clear claude
```

Telemetry scripts (`git-status.sh`, `system-stats.sh`, `claude-code-hook.sh`, `disk-free.sh`) and integration snippets live in [examples/](examples).

## Notes

- Accessibility permission is only needed for synthetic keys (`esc`, `keystroke`) and modifier peeks. To keep Accessibility grants across local rebuilds, create a self-signed Code Signing cert named `TouchBar Canvas Dev` in Keychain Access (`build.sh` picks it up automatically, or set `TBC_SIGN_IDENTITY`).
- Full architecture, schema, and widget options: [SPEC.md](SPEC.md).

## Uninstall

Quit TouchBar Canvas from the menu bar (and disable **Launch at Login** in Settings if enabled), then remove the app, CLI symlink, and config:

```bash
rm -rf /Applications/TouchBarCanvas.app /usr/local/bin/tbc ~/.local/bin/tbc ~/.config/touchbar-canvas
```

## License

[MIT](LICENSE)
