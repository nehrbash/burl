# Burl on Hearth

Burl's styled desktop as a Hearth config root. Hearth supplies the mechanism
(renderer, panel host, theme and frame hooks); this directory supplies every
panel, colour, ornament and asset.

Run a Hearth entry point against it:

    hearth --config ~/src/burl/hearth panel audio

`--config` is the config root of ADR-017. Without it Hearth reads
`$XDG_CONFIG_HOME/hearth/active`, and with no such directory it runs its neutral
default.

## Layout

| Path | Contents |
|---|---|
| `config.scm` | `configure!`: loads `tokens.json`, installs the woodland frame, registers the panels with `define-panel` |
| `panels.json` | surface (`popout`, `window`) and maximum size per panel; the single source Rust reads |
| `tokens.json` | woodland colours, spacing and font sizes, including Burl's own `bark` |
| `workers.json` | extra hub workers: `burl-tasks`, run through `libexec/tasks-worker` (`scheme/burl/tasks-worker.scm`) |
| `scheme/bar.scm` | the controller `hearth bar` starts; `(burl bar)` draws the woodland bar and drives popouts |
| `settings.json`, `task-actions.json` | Burl's keybinds, screenshot cache and wallpaper fallback paths, and the four Emacs task expressions the reminders panel may run |
| `scheme/burl/` | `(burl frame)`, `(burl tokens)`, `(burl legacy-scale)`, `(burl panel-kit)`, `(burl bar)`, `(burl hypr-ipc)`, `(burl tasks-worker)`, `(burl bluetooth-audio)`, `(burl notification-popups)`, `(burl volume-osd)` |
| `scheme/burl/panels/` | one `(burl panels NAME)` module per panel, exporting the hooks `(hearth panel)` resolves |
| `assets/woodland/` | the bar's art, with its `LICENSE-BURL` |
| `shaders/`, `fixtures/effects/` | `moon.wgsl` and its texture, kept for the later shader ADR |
| `snapshots/` | `m5-workspaces.png` and the three `panel-host-*.png` renders |
| `parity/` | the Rust workspace-bar parity tests and fixture, kept as the reference for the bar rewrite |

`launcher` and `pam` are copied but not registered: the launcher needs a window
descriptor option Hearth does not have yet, and `pam` is a lock-screen helper.
`cheatsheet` is registered but its keybind request still belongs to the host.

## Tests

From this directory, with Hearth's `scheme/` on the path:

    guile --no-auto-compile -L ../../hearth/scheme -L scheme -L tests tests/audio_ui.scm

Every `tests/*.scm` is a standalone script that exits non-zero on failure;
`fixture` scripts print scene JSON instead. `tests/burl_config.scm` checks that
`panels.json`, the registry and `tokens.json` agree.

Panels that start workers find the Hearth binaries through `HEARTH_BIN`, or the
directory of the first `hearth` on `PATH`, or the directory of the `hearth`
process that spawned the panel.

Render a panel through the panel host and read it:

    guile --no-auto-compile -L ../../hearth/scheme -L scheme tests/render-panel.scm audio > /tmp/audio.json
    hearth stage snapshot /tmp/audio.json /tmp/audio.png --size 1000x800
