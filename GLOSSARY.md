# Logitech Panel

An Omarchy bar widget that shows and changes the state of Logitech keyboards and mice through OpenLogi.

## Language

**Device**:
A Logitech keyboard or mouse that OpenLogi lists, whether online or not.
_Avoid_: Peripheral, gadget, hardware

**Offline Device**:
A Device OpenLogi lists but cannot reach right now, for example a keyboard that is asleep or switched to another Channel.
_Avoid_: Disconnected, missing

**Capability**:
A feature a Device announces it supports, such as backlight, Fn lock or Easy-Switch. The panel offers a control only for the Capabilities a Device announces.
_Avoid_: Feature, support flag

**Agent**:
OpenLogi's background service, the one program that owns the Devices and answers the panel's requests.
_Avoid_: Daemon, server, backend

**Blocker**:
A condition outside the plugin that keeps it from reaching the Devices: OpenLogi not installed, the Agent not running, another program (such as Solaar) holding the Device, or an answer from OpenLogi the plugin cannot read.
_Avoid_: Error, failure

**Phase**:
What the panel shows before it can list the Devices: starting, searching, none, a Blocker, or ready.

**Channel**:
One of a Device's Easy-Switch host slots, numbered from 1. A Channel is either paired with a host or empty.
_Avoid_: Slot, host, profile

**Current Channel**:
The Channel the Device is talking to right now. Switching away from it moves the Device to another host.

**Backlight Card**:
OpenLogi's own on-screen indicator for the keyboard backlight level, a window of class `openlogi-backlight-osd`. The plugin hides it while it runs and shows the OSD instead.

**Backlight Notification**:
The HID++ long report (`0x11`, function 0, software id 0) a Logitech keyboard sends when its own backlight key changes the level, before OpenLogi's card opens. The plugin listens to it read-only and the first one from a learned pair confirms that pair; the feature index is never hard-coded.
_Avoid_: Event, key event, HID event

**Answer**:
A HID++ long report (`0x11`) carrying a non-zero software id, sent by a Device in reply to a request OpenLogi made. The Listener sees it read-only and learns the backlight pair from the answer to the start-up backlight read, without ever sending a request itself.
_Avoid_: Response, reply, result

**Listener**:
The long-running `openlogi-bridge watch` process that reads HID++ reports (Backlight Notifications and Answers) from the Logitech hidraw nodes. It only reads; it never writes to a node or sends a HID++ request.
_Avoid_: Watcher, daemon, HID client

**OSD**:
Omarchy's on-screen indicator (the shell's `omarchy.osd` plugin), the one the brightness and volume keys show. The plugin shows it with the keyboard icon when a backlight key changes the level, with the level as `<level> / <max>` (`0 / <max>` while the backlight is off).
_Avoid_: Popup, toast, notification

**Bar Battery**:
The battery the bar icon shows: the lowest charge among the online Devices.
_Avoid_: Main battery

**Low Battery Warning**:
A desktop notification sent once per discharge when a Device falls to 15%, and again at 5%. A discharge ends when the Device charges, is full, or climbs back above 20%; a Device that goes offline or reports no level stays in the same discharge. A Device is recognised by its name, so reconnecting does not start a new discharge.
