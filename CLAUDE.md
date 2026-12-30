# Airlock - Claude Code Guide

## What is Airlock

macOS window manager that enforces workspace isolation. Cmd+Tab cycles apps within the same workspace. Cmd+` cycles windows of the same app within the same workspace. Focus stealing from other workspaces is blocked by default.

## Build & Test

```bash
./build.sh        # Build and run tests (does not disrupt running app)
./deploy.sh       # Release build → /Applications/Airlock.app → launch (only when asked)
```

- Swift project built with Xcode (`Airlock.xcodeproj`).
- Use `-derivedDataPath .xcode-build` to keep build artifacts local to the repo.
- `build.sh` may use ad-hoc signing because it does not install an artifact. `deploy.sh` must use a stable signing
  identity so macOS preserves Accessibility permission across rebuilds.

## Event log

Airlock records its focus decisions to JSON lines, one object per line. Read this first when asked why focus moved.

- Release: `~/Library/Logs/Airlock/events.jsonl`. Debug builds: `~/Library/Logs/Airlock/events-debug.jsonl`.
- Rotation at 10 MB to `events.jsonl.1`, `.2`, and so on, keeping five archives. Read archives in ascending number, then the active file. Read each file separately. Skip a line that doesn't parse.
- Every line has `ts` (local time, milliseconds), `_event`, and `airlockPid`.

Records:

- The six `airlock subscribe` events, with the same fields. `focus-changed` has a window id but no app; the `window-detected` line earlier in the same run names the app.
- `focus-blocked` records a focus report Airlock refused. It names the rejected window, the previous focus, the effective `mode`, and any `restoreAction` and target Airlock requested. It cannot confirm that macOS honored the request. Check the `reason` field.
  - `prevent-focus-stealing` means the configured mode refused the change.
  - `pending-click` means the app reported a hidden window while the user was clicking its visible window (`clickedWindowId`). Airlock waits for the click to finish without requesting focus (`restoreAction` is `none`).
  - `workspace-loop` means the app that got focus less than 750 ms earlier reported another of its windows on a hidden workspace. This applies in every mode, including `off` and inside a grace window. Several in a row for one app mean the app kept reporting other windows while Airlock held focus still.
- `launch-key-pressed`: the user pressed Return or Enter, in any app. `sourceAppBundleId` identifies the recipient when available. For one second, the next activation that `prevent-focus-stealing` would block is pulled to the focused workspace instead. With `raycast-app-launches`, Return in Raycast also handles shared workspaces and focus-protection-off mode: browsers open a window here if needed, other apps come here.
- `app-window-state`: the app's own account of its windows, read when Airlock refused a `workspace-loop` hop and before Airlock pushed focus back. It follows the `focus-blocked` line with the same `rejectedWindowId`. It names the windows the app calls focused (`focusedWindowId`) and main (`mainWindowId`), whether the app was active or hidden, and the frontmost app. `windows` lists every window the app reports, including popups Airlock doesn't manage: position, size, `subrole`, `isMain`, `isMinimized`, `isFullscreen`, `isModal`, `sheetCount`, plus Airlock's `workspace` for it and whether Airlock has it `parked`. A field the app didn't answer is absent. `captureMs` is how long the app took to answer. Look for a window with a sheet or a dialog subrole, a main window that differs from the focused one, or a parked window positioned on a visible monitor. Titles are not logged.
- `window-pulled`: Airlock moved an activated window (`windowId`, `appBundleId`) from `fromWorkspace` to `toWorkspace` and focused it, in place of a `focus-blocked`. A block with no `launch-key-pressed` in the second before it means Airlock saw no Return press.
- `link-opened`: Airlock is the default web browser and passed a clicked link to `browserBundleId` while `workspace` was focused. `action` is `tab` (the link went to the browser's window `windowId` on that workspace), `new-window` (the browser had no window there), or `forward` (the browser chose the window, so focus may follow it to another workspace). The link itself is not logged.
- `app-activated`: macOS activated an app (bundle id, pid).
- `ax-notification`: an app told Airlock that a window was created, destroyed, minimized, restored, or became the app's focused window (`AXFocusedWindowChanged`). Names the `notification`, the app (bundle id, pid), and the `windowId` it is about, which is absent for a destroyed window. It is written when the notification arrives, so it shows what the app claimed even when no `focus-changed` follows. Moves and resizes are not logged.
- `native-focus-requested`: Airlock asked macOS to focus `windowId`. `action` is `raise-window` (make it the app's main window, raise it, activate the app) or `activate-app` (activate the app only). A focus change with no such line shortly before it was not Airlock's request.
- `windows-parked` and `windows-unparked`: a workspace switch made Airlock move the listed `windowIds` of `workspace` into a screen corner (the workspace got hidden) or back (it got shown). Written only for windows that changed state. When an app reports a new focused window right after one of these, check whether that window is in the list.
- `app-unanswered`: a running app (bundle id, pid) didn't answer when Airlock asked for its window events. A launching app does this briefly. A hung or suspended one keeps doing it, and Airlock doesn't manage its windows until `app-answered` follows for the same pid. Airlock asks again on its own, waiting up to 30 seconds between attempts.
- `grace-opened`: a user action opened the one-second window in which focus changes are allowed. `source` is mouse-down, mouse-up, hotkey, cli, space-change, enable, or link (Airlock passed a clicked link to the browser). A block with no `grace-opened` in the second before it is a block of an app-initiated activation.
- `started` (version, git hash, build flavor), `stopping`, `paused`, `resumed`. Starting a debug build pauses the release app.
- `heartbeat`: written after an awake minute with no other line.
- `capture-gap`: `count` records dropped or unconfirmed between `firstTs` and `lastTs`. It is the first line of the next successful write.

Judging coverage: inside one run (one `airlockPid`), a moment is covered if a later line from that pid exists and no `capture-gap` range contains it. An empty covered stretch means Airlock saw no event. Only the tail of a run that ended without `stopping` is uncertain (a crash or kill). Between `paused` and `resumed`, Airlock was not managing focus. `prevent-focus-stealing` is often off under `[multi-monitor]` in the config, so check the `mode` on blocks.

`~/Library/Logs/Airlock/events.log` is an old September 2026 capture, almost all reconnect errors. Ignore it.

## Project-specific PR notes

Always use `--repo jss367/Airlock` with `gh pr create`.
