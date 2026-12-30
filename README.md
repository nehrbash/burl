# Burl

Burl is a Hyprland desktop built on [Hearth](https://github.com/nehrbash/hearth).
It includes a bar, launcher, notifications, lock screen, media controls,
wallpaper tools and an animated woodland desktop.

The [Cellar Guix channel](https://github.com/nehrbash/cellar) packages Burl and
provides its Home and System services. Personal machine configuration belongs
in the consuming Home/System configuration.

`hearth panel NAME` opens a panel, such as `apps`, `dashboard` or `settings`;
the desktop's Shepherd services do the rest. `burl scheme` and
`burl wallpaper` manage appearance, and `burl shell TARGET FUNCTION` drives the
running desktop from scripts and keybinds. User settings and state
live under the XDG configuration, state and cache directories. The shell's
settings UI writes `~/.config/burl/shell.json`; keep that file writable.

Apps → Burl launch preferences selects applications for Burl actions. File and
media choices can follow the desktop's MIME associations with “Desktop default”.
These preferences do not change system defaults or compositor keybindings.
Selected applications are saved by desktop-entry ID and resolved when launched;
custom command arrays remain supported in `general.apps`.

Wallpaper & style → Colours selects a palette for panels, text and controls.
Nocturne pairs neutral dark surfaces with brass accents; other schemes include
light appearances where supported. Painted artwork keeps its original colours.

Schemes of your own go in `~/.config/burl/schemes/NAME/FLAVOUR/MODE.txt`, one
`role rrggbb` pair per line as in `cli/data/schemes`. They join the bundled ones
and win over a bundled file of the same name. The desktop adjusts any role that
would be unreadable where its panels draw it.

## Launcher search

Type filters can follow the query: `steam >app` is equivalent to `>app steam`.
Use `>app|roam steam` to search both types, or `>app steam >roam notes` for
independent queries. Text before the first filter applies to every branch.
Singular and plural type names work; Tab completes filter names.

Use `>steam` for installed Steam games, or `>games` for Steam games and game
applications. Local Steam, Flatpak, and Guix sandbox libraries refresh when
installations change; cached artwork supplies covers. Steam support runtimes are
excluded, but other installed tools may appear. Source and category visibility
rules in Settings → Panels → Launcher also apply to Steam games.

Select a Spotify playlist with Enter or a click to browse its tracks. Tracks load
on demand and connect to their playlist node. Escape returns to the prior search;
Shift+Enter opens the Play action. Selecting a track starts playback without closing the playlist.

Use `report >file` to find files, or `>file|roam report` to include notes.
File search starts after three nonspace characters and a short typing pause.
It searches under your home directory, skipping hidden files, symlinks and common
build/cache directories. Results are capped at 60; the status reports incomplete
scans. Set `BURL_FILE_SEARCH_ROOT` to restrict the search to another directory.
Leaving the file filter cancels work and removes file nodes.
`>file re:.*\.(org|md)$` searches paths with a regular expression. Wrap patterns
containing filter-like text in slashes: `>file re:/draft >app notes/`.
Escape a literal slash as `\/` inside that form; use `re:^/home/` for a bare
absolute-path pattern. A following filter starts another search branch.

Exact names rank first, followed by prefixes, whole-word starts, substrings,
and fuzzy matches. Every query word must match; app descriptions and keywords
can contribute lower-ranked results. Long words tolerate one typing error.
Arrows navigate spatially within matching nodes; Tab and Shift+Tab cycle by
rank. Search, playlist, and selection survive closing and reopening the launcher.
Ctrl+A/E move to the start/end; Ctrl+K kills to the end and Ctrl+Y yanks.
Alt+Backspace/D delete the previous/next word; Alt+B/F move by word.
Alt+1…8 select nearby graph nodes. Clearing text keeps an open playlist;
Escape returns to the search outside it.

Settings → Bluetooth → Enable Bluetooth at startup controls
`services.bluetoothAutoEnable` (default: true). Burl enables adapters when the
desktop starts or an adapter appears. Turning Bluetooth off manually lasts
until Burl restarts or the adapter is reconnected; disabling the startup
preference leaves the current power state unchanged.

Settings → Network enables Tailscale in the network popout; Settings → Syncthing
enables its bar indicator. Tailscale shows peers and addresses, copies IPs, connects
or disconnects, and selects an exit node. It requires the `tailscale` CLI and
a running daemon; control actions require permission to manage that daemon.

Syncthing shows local folder progress and connected devices, pauses/resumes
folders or devices, rescans folders, and opens its web interface. It reads the
API key from `$XDG_STATE_HOME/syncthing/config.xml` (defaulting to
`~/.local/state/syncthing/config.xml`). Set a different configuration path and
loopback HTTP address on its settings page if needed. Credentials stay outside
Burl's settings. Status refreshes every 30 seconds; folder progress describes
this device's copy, not confirmation that every peer has received it.


In Settings → Panels → Launcher → Commands, add or edit a command's name,
keyword, description, executable and default arguments. Enable “Allow extra
arguments” to append arguments typed after its exact keyword, such as
`>editor "file with spaces" --flag`. Quotes group arguments; variables, pipes
and command substitutions stay literal. Changes persist in `shell.json`.
Commands marked dangerous follow the existing “Enable dangerous actions” setting.

## Hyprland integration

Cellar installs the Lua modules under `~/.config/hypr/burl/`. In a custom
Hyprland Lua configuration, load plugins before the theme so it can style them:

```lua
local config = os.getenv("XDG_CONFIG_HOME") or os.getenv("HOME") .. "/.config"
local burl = dofile(config .. "/hypr/burl/init.lua")
burl.plugins({ hyprbars = false })
local theme = burl.theme()
theme.apply()
```

`theme.apply(overrides)` accepts a nested `hl.config` table to override colour
roles. `theme.rgb(role)` and `theme.rgba(role, alpha)` supply colours for custom
rules and title-bar buttons. Missing palette entries use Nocturne defaults.
`burl.plugins(defaults)` loads the plugins listed in Home's `hypr-plugins.lua`,
applying the choices saved from Burl's Hyprland settings page; `defaults` sets
a plugin's state until a choice is saved, and others load. Personal layouts,
bindings and application rules remain in the consuming configuration. Cellar's default configuration imports Burl directly.

Theme changes atomically write `hypr/scheme/current.conf` and reload the active
Hyprland instance, preserving disabled outputs. Offline changes take effect at the next compositor start;
reload failures are logged and the saved palette remains available for retry.
Disable this integration with `theme.enableHypr: false` in `burl/cli.json`.

`theme.cursor` in the same file, `{"source": "/path/to/icons/Theme", "colour": "ff8300"}`,
makes `~/.icons/Burl` from an Xcursor theme with its fill colour turned into the
scheme's primary colour, and switches Hyprland to it. `burl scheme apply` writes
the current scheme to every target again.

The same directory provides `lib.lua` (bindings, submaps and rules),
`actions.lua` (panels, media and session actions), and configurable workspace
autostart and scratchpad helpers. Import the helpers you use with `dofile`;
construct them during config loading so their state follows the compositor's
configuration lifecycle. They do not choose your keybindings or applications.

A custom configuration must call `actions.resume_lock()` first in its
`hyprland.start` handler: it locks a session that logged in without a password,
or whose lock died with the compositor.
Set `misc.allow_session_lock_restore` too, so that a lock that dies can be
replaced without leaving the session.

## Development

`hearth/` is the desktop, a [Hearth config root](hearth/README.md): panels, bar
and workers in Guile, with their art. `hyprland/` is the Lua library. `cli/`
contains the C++ `burl` appearance tool, whose colour output is pinned by
`tests/colour-oracle`. `bin/` contains runtime helpers, and `assets/` with
`scripts/` the sources that the desktop's art is built from. Guix recipes live
in Cellar.

Run `make check`, with a Hearth checkout in `../hearth` or named by `HEARTH=`.

The `archive/quickshell` branch keeps the desktop's earlier Quickshell version.

The optional Org/task integration requires a compatible Emacs configuration;
it is not required to use the desktop shell. Guix actions are configurable
command arrays; the default action runs `guix pull`.

Desktop defaults can be supplied as JSON through `BURL_DEFAULTS_FILE`.
Values in the writable `shell.json` override those defaults. Restart the shell
after changing the defaults file. Optional personal integrations use
`BURL_CALENDAR_FILE`, `BURL_EMACS_STATE_DB`, `BURL_ORG_ROAM_DB`, and
`BURL_EMACS_INTEGRATION=1` for task actions. They are disabled by default.

`BURL_MANAGE_LLAMA=1` lets performance mode pause a running Shepherd
`llama-server` service and resume it afterward. It is disabled by default.

The Windows boot action is hidden unless `session.commands.windows` is set
in the desktop defaults or user settings. Its command must select the next
boot target without prompting; Burl reboots only after it succeeds.
