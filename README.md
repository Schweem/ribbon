# ribbon

Config-driven Touch Bar replacement for macOS. (Should) work on all touch bar supported macs T1&T2. 

## Build & Install

```bash
./scripts/build.sh                 # build build/Ribbon.app and ribbon-cli
./scripts/build.sh --universal     # build universal arm64 + x86_64 bundle
./scripts/run.sh                   # build and launch
./scripts/install.sh --install-cli # install to /Applications and symlink ribbon
./scripts/test.sh                  # run unit tests
```

Add `--configure-touchbar` to `install.sh` if the Control Strip tray icon isn't visible. If you use [`just`](https://github.com/casey/just), equivalent recipes (`just build`, `just install`, `just run`, `just test`, `just clean`) are defined in [justfile](justfile).

## Config

Config lives at `~/.config/ribbon/config.json` (override with `RIBBON_CONFIG`) and hot-reloads on save. Edit it directly or via **Settings…** from the menu bar icon.

Default layout: [config/default-config.json](config/default-config.json).

## `ribbon` CLI & Examples

```bash
ribbon status
ribbon state controls      # 'auto' clears manual override
ribbon toggle-native
ribbon push claude --symbol sparkles --label 5h --value 82% --progress 0.82
ribbon clear claude
```

Telemetry scripts (`git-status.sh`, `system-stats.sh`, `claude-code-hook.sh`, `disk-free.sh`) live in [examples/](examples). See [docs/ipc-and-cli.md](docs/ipc-and-cli.md) for full CLI flags, Unix socket protocol, and tmux/Neovim/Raycast/AI agent recipes.

## Documentation

- [Configuration Reference](docs/configuration.md) — JSON schema, hot-reload, built-in widgets, actions, and telemetry payload format
- [IPC, `ribbon` CLI & Integrations](docs/ipc-and-cli.md) — CLI commands, NDJSON socket protocol, push telemetry, and integration recipes
- [Architecture](docs/architecture.md) — Engine internals, Route B host, 5-layer state stack, system services, and codebase map
- [Changelog](CHANGELOG.md) — Release milestones

## Notes

- Accessibility permission is only needed for synthetic keys (`esc`, `keystroke`) and modifier peeks. To keep Accessibility grants across local rebuilds, create a self-signed Code Signing cert named `Ribbon Dev` in Keychain Access (`build.sh` picks it up automatically, or set `RIBBON_SIGN_IDENTITY`).

## Uninstall

Quit Ribbon from the menu bar (and disable **Launch at Login** in Settings if enabled), then remove the app, CLI symlink, and config:

```bash
rm -rf /Applications/Ribbon.app /usr/local/bin/ribbon ~/.local/bin/ribbon ~/.config/ribbon
```

## License

[MIT](LICENSE)
