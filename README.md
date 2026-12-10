# Logitech Panel

Logitech keyboards and mice in the Omarchy bar: battery, backlight, Fn lock
and Easy-Switch channels.

Powered by [OpenLogi](https://github.com/AprilNEA/OpenLogi). This project is
not affiliated with OpenLogi or Logitech.

- The bar shows the device glyph, with 󱐋 while charging, and, with
  `showPercentage` on, the lowest battery among the devices that are on.
  The entry takes the warning color at 15% or less on battery, and dims
  while every device is asleep or out of range.
- The tooltip has one line per device: `MX Keys Mini — 80%`, or `offline`.
- A click opens the panel, one block per device: battery state, then the
  sections the device announces to OpenLogi. Backlight: on/off, automatic
  brightness (the light sensor) and the level. Fn lock: whether the top row
  sends F1–F12 or media keys. Easy-Switch: the channels, which one is in use
  and the name each computer gave it.
- Easy-Switch is read-only: OpenLogi 0.9.0 cannot move a keyboard to another
  channel ([AprilNEA/OpenLogi#650](https://github.com/AprilNEA/OpenLogi/issues/650)).
  Use the Easy-Switch keys.
- The keyboard's backlight keys show the Omarchy OSD, with the level as
  `<level> / <max>` (`0 / <max>` while the backlight is off), and OpenLogi's
  own backlight card is hidden while the plugin runs. At start, one backlight
  read teaches the plugin the keyboard's answer, so every press, the first
  included, shows the OSD at once; if no answer is seen or the keyboard's
  hidraw node is not readable, the card-opening read still shows it.
- A notification at 15% and another at 5%, once per discharge.
- When something stops the panel from reaching the devices (OpenLogi missing,
  its agent stopped, Solaar holding the devices), the bar shows 󰀦 and the
  panel names the problem and the command that fixes it. The plugin never
  installs or starts anything by itself.
- Settings: `showPercentage` (default off; a right click on the bar entry
  flips it) and `lowBatteryWarnings` (default
  on).
- IPC: `omarchy-shell com.aeonarc.logitech-panel open|close|toggle|refresh`.

Tested only with an MX Keys Mini over Bluetooth. Other devices OpenLogi lists
show up with whatever controls they announce; reports are welcome.

## Requirements

[OpenLogi](https://github.com/AprilNEA/OpenLogi) 0.9 and its agent:

```sh
yay -S openlogi-bin
systemctl --user enable --now openlogi-agent
```

Solaar and OpenLogi cannot share a device. If Solaar is installed, quit it
and turn off its autostart.

## Installation

```sh
omarchy plugin add https://github.com/AeonArcHQ/omarchy-logitech-panel --enable
```

## Removing

```sh
omarchy plugin remove com.aeonarc.logitech-panel
```

The plugin hides OpenLogi's backlight card with a Hyprland runtime rule named
`omarchy-logitech-panel-hide-backlight`, and disables that rule when it
unloads. If the plugin was deleted while the shell was not running, clear the
rule by hand:

```sh
hyprctl eval 'hl.window_rule({ name = "omarchy-logitech-panel-hide-backlight", match = { class = "^openlogi-backlight-osd$" }, enabled = false })'
```

A Hyprland restart also clears runtime rules. Version 1.0.2 and earlier added
the rule without a name, so it stays after an update until the next config
reload: run `hyprctl reload` once after updating.

## How it works

- `openlogi-bridge`: Python helper. `snapshot [--details]` reads OpenLogi's
  JSON API (`openlogi api devices`, `fn-lock`, `easy-switch`) and the
  `openlogi backlight` command, and prints one bounded JSON object.
  `watch` is long-running: it finds Logitech hidraw nodes through sysfs, opens
  them with `O_RDONLY` only, and prints one JSON line per HID++ long report:
  notifications and the Device's answers to OpenLogi's requests, marked
  `answer: true|false`. It ignores short reports, rescans on reconnect, and
  exits quietly when no node is readable. It never writes to a node; the
  `uaccess` tag from OpenLogi's udev rule is what makes it readable.
  `backlights` reads the backlight state of the online Devices that have the
  Capability, for the OSD; `backlights --device <name>` (repeatable) reads
  only those names, without the inventory and Solaar checks, because the last
  snapshot already chose them. `set <device> fn-lock|backlight <value>` accepts
  only a fixed vocabulary and refuses devices that are not online.
- `Model.js`: what the bar, the tooltip, the panel, the warnings and the
  backlight OSD show, and how a backlight pair is learned from an answer or a
  notification.
- `Service.qml`: polls the bridge (every minute with the panel closed, every
  4 s with it open), sends changes one at a time, and hides OpenLogi's
  backlight card with a named runtime Hyprland rule that is disabled on
  unload. `LogitechPanel.qml`: bar entry and panel.
- The plugin never sends HID++ requests and never writes to a device: it only
  listens read-only to the keyboard's Backlight Notifications and to its
  Answers to OpenLogi. See
  [ADR 0001](docs/adr/0001-openlogi-as-the-engine.md) and
  [ADR 0002](docs/adr/0002-listen-to-hidpp-notifications.md).

## Development

```sh
git config core.hooksPath .githooks   # once per clone: enables the pre-commit hook
tests/check.sh                        # i18n, unittest, qmltestrunner, plugin validate
```

After changing QML, run `omarchy restart shell`; hot reload does not replace
a panel already loaded. QML errors show up in
`journalctl --user | grep LogitechPanel.qml`.

`tools/repro-open.sh` restarts the shell, opens the panel and compares a
capture taken right after opening with one taken 3 s later: it exits 1 (RED)
when sections arrived late. Pass `reopen` to measure a second opening, and set
`PANEL_GEOMETRY` (`"x,y wxh"`) to where the panel opens on your monitor.

## Releasing

1. Bump `"version"` in `manifest.json` and commit it as `Release <version>`.
2. Tag that commit with an annotated tag: `git tag -a v<version> -m v<version>`.
3. Push the commit and the tag, then wait for the `check` workflow to pass.
4. Publish a GitHub release for the tag with English notes, one line per
   change a user can see, linking the issue it closes (`(#1)`).
5. Ask the Omarchy plugin marketplace to verify the release commit: open an
   issue with its [verify form](https://github.com/omacom/omarchy-plugin-marketplace/issues/new?template=verify-plugin.yml),
   action "Verify and publish a newer upstream commit", with the full SHA of
   the `Release <version>` commit. The marketplace verifies one exact commit:
   until a maintainer approves the new one, and after any later push to
   `main`, the plugin page shows "Update unverified".

## License

MIT.
