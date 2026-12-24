# Airlock [![Build](https://github.com/jss367/Airlock/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/jss367/Airlock/actions/workflows/build.yml)

[Download Airlock for Mac and get started](https://jss367.github.io/Airlock/)

Airlock is a workspace and tiling window manager for macOS, built around keeping each workspace focused on its own apps and windows.

![Airlock switches between Work apps, expands to all workspaces, and brings Chat over from Home](assets/workspace-switching.gif)

Hold **⌘Tab** and press **Space** or **A** to see every workspace. Release **⌘** to visit a window, or press **Return** to bring it here. **Send Window Back** in the menu bar restores its original placement. The demo uses sample windows in Airlock’s switcher.

When Airlock claims Cmd+Tab, it temporarily disables the matching native app-switcher hotkey. It restores keys it owns on pause, normal quit, and SIGTERM/SIGHUP while its event loop is responsive. After a fatal crash or force kill, relaunch Airlock to restore those keys; recovery runs before the Accessibility permission wait. Logging out also resets the native hotkeys.

When Airlock quits normally, gets SIGTERM or SIGHUP, or updates itself, it saves which workspace each window is on to `~/Library/Application Support/dev.airlock/workspace-state.json`. On the next launch it puts each window that is still open back on its workspace, at its floating position or its place in the tiling layout, and shows the same workspace on each monitor. While managing windows, Airlock also checks for layout changes every 30 seconds and atomically saves a checkpoint when needed. After a crash or force quit, recovery uses the last checkpoint. Windows opened while Airlock was off land on the visible workspace as usual.

## Features

- **Workspace isolation.** With the default bindings, `Cmd+Tab` cycles apps in the current workspace and `Cmd+backtick` cycles windows of the same app in that workspace. Airlock blocks focus stealing from other workspaces, marks the workspace that asked in the menu bar, and takes you there with `Option+backtick`.
- **Keyboard-driven tiling.** Arrange windows in tile, accordion, or floating layouts, with workspaces across multiple monitors.
- **Workspace-aware app launching.** Launch or summon apps through keybindings and the built-in app launcher.
- **Visual controls.** A quick switcher, workspace overview, keyboard visualizer with binding editing, and configurable focus flash help you navigate.
- **Plain-text configuration and scripting.** Configure Airlock with TOML and control it with the `airlock` command-line tool.
- **No need to disable System Integrity Protection.** Airlock manages windows through macOS Accessibility permissions.

The app switcher size can be changed in Settings → Appearance. App icons wrap into centered rows when they exceed the available width. Cmd+Tab follows the apps from left to right, then continues on the next row; Shift+Cmd+Tab reverses that order. The window preview strip scrolls horizontally. When the apps in the switcher come from more than one workspace, as with `app-switching-scope = 'all'` or `shared-workspaces`, each app icon and window preview shows its workspace name in a corner badge. When the panel is taller than the usable screen, scroll vertically to reach all content and the key hints.

## Try a project workspace

- **Workspace Templates → New Coding Project…** opens a folder in your chosen editor and Terminal alongside a browser. Save a layout of your own with **Save Current Workspace…**.
- **Settings → General → App preferences** lets you bring an app here, visit it, open a window per workspace, follow a project folder, or assign it to a workspace.
- **⌃⌥W** opens the overview. Set nicknames, hints, colors, and icons in the [workspace configuration](docs/guide.adoc#workspace-preferences).
- **⌥Space** searches local windows and apps. **⌥Return** brings a selected window here. Start a query with `?` and press Return to search Google.
- **Recent Activity** shows blocked focus requests and automatic moves. **Undo Last Window Action** reverses a move, summon, resize, or layout change.
- **About Airlock → Welcome to Airlock → Try Workspace Switching** lets you practice with sample windows.

## Status and installation

Airlock is in early development. Configuration and behavior may change.

Download the app and command-line tool from [GitHub Releases](https://github.com/jss367/Airlock/releases/latest). The release ZIP supports Apple Silicon and Intel Macs running macOS 26 or later. Extract it, move `Airlock.app` to `/Applications`, and link the command-line tool inside the app to a directory on your `PATH`:

```sh
mkdir -p ~/.local/bin
ln -sf /Applications/Airlock.app/Contents/Helpers/airlock ~/.local/bin/airlock
```

The link keeps the command-line tool at the same version as the app when the app updates. On first launch, a welcome window asks for Accessibility access; Airlock starts as soon as you turn it on in **System Settings → Privacy & Security → Accessibility**, with no relaunch.

Use **Check for Updates…** in the menu bar menu, or the button in the **About Airlock** window, to check for a newer stable release. When an update is available, **Install Update** downloads it, replaces the app, and relaunches it. Accessibility permission carries over. Checks run only when you ask for one.

To build from source, install Xcode with Swift 6.2 or later. From a checkout of this repository:

```sh
./build.sh
```

This builds the app and command-line tool and runs the tests. To install and launch your build:

```sh
./deploy.sh
```

`deploy.sh` stops any running Airlock instance, rebuilds and tests, replaces `/Applications/Airlock.app`, links `~/.local/bin/airlock` to the command-line tool inside the app, and launches the app. Add `~/.local/bin` to your `PATH` to use `airlock` from a terminal. Grant Airlock access in **System Settings → Privacy & Security → Accessibility** when prompted.

See [development instructions](dev-docs/development.md) for toolchain setup and other build options.

## Configuration and documentation

Copy the [default configuration](docs/config-examples/default-config.toml) to `~/.airlock.toml`, or use **Open Config File** in the menu bar. Airlock also supports `~/.config/airlock/airlock.toml` (or `$XDG_CONFIG_HOME/airlock/airlock.toml`); keep your config in only one location. Use **Reload Config** or `airlock reload-config` after editing, or enable `auto-reload-config`. **Settings…** in the menu bar edits the common options for you and shows your key bindings.

- [User guide](docs/guide.adoc): configuration, layouts, workspaces, and monitor arrangement.
- [Command reference](docs/commands.adoc): commands and examples. Run `airlock --help` or `airlock <command> --help` in a terminal.
- [Workflow examples](docs/goodies.adoc): shortcuts and scripting recipes.
- [Programmable keyboard shortcuts](docs/goodies.adoc#programmable-keyboard): nudging, snapping, monitor movement, and maximize/restore with one held key.
- [Architecture](dev-docs/architecture.md): how the app and command-line tool fit together.

## Bugs and contributions

Report bugs and propose features in [GitHub Issues](https://github.com/jss367/Airlock/issues). See [Contributing](CONTRIBUTING.md) for what to include and how to submit a pull request.

## License and origins

Airlock is derived from [AeroSpace](https://github.com/nikitabobko/AeroSpace) and builds on its tiling and workspace foundations. It is developed independently, with a focus on workspace isolation and integrated navigation tools.

Airlock is licensed under the [MIT License](LICENSE.txt). See [dependency licenses](legal/README.md) for bundled third-party software and attribution.
