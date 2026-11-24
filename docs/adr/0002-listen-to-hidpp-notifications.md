# Listen to HID++ notifications read-only; requests stay with OpenLogi

Issue #4 found that a backlight key on the MX Keys Mini never reaches the
input layer: the keyboard changes the light itself and sends an unsolicited
HID++ long report (`0x11`, function 0, software id 0) on its hidraw node,
before OpenLogi's backlight card opens. Only OpenLogi's Agent receives that
report today, so the plugin used to learn of a press when the card appeared
and then paid for a `openlogi backlight … status` read plus a 300 ms poll.
The same capture showed the report carries the number of levels and the new
level, and that the node is readable by the logged-in user through OpenLogi's
udev `uaccess` tag. It also showed the feature index is per device and cannot
be asked for without sending a request.

ADR 0001 says the plugin never speaks HID++ itself. This ADR amends that
sentence for one narrow case.

## Decision

The plugin may open a Logitech hidraw node read-only (`O_RDONLY`) and read its
unsolicited HID++ notifications. It may not write to the node, and it may not
send a HID++ request. Every read that needs a request and every change stays
with OpenLogi, exactly as ADR 0001 says.

A long-running `openlogi-bridge watch` finds the Logitech nodes through sysfs
(`HID_ID` vendor `046D`), reads them with `select`, rescans every few seconds
and after a node errors or disappears, and prints one JSON line per
notification. Short reports and answers (non-zero software id) are ignored.
The bridge exits quietly when no node is readable; the card-opening read from
#3 then keeps working.

The plugin does not hard-code the backlight feature index. When OpenLogi's
card opens, today's read gives the level and the number of levels; the newest
kept notification with the same two numbers marks that source and feature
index as the backlight. A later notification from that pair shows the Omarchy
OSD at once, with the notification's level clamped to the learned steps.
Learned pairs live only in memory while the shell runs.

## Consequences

- The OSD for a backlight key no longer waits for OpenLogi's card or a read;
  the first press on a fresh shell still uses the #3 path to learn the pair.
- The listener is additive. Without a readable node, a learned pair or a
  running listener, the card-opening read and the 300 ms poll behave as they
  did before this decision (#3).
- Tests cover that the listener opens nodes read-only and that short reports
  and answers print nothing.
- Reconnects renumber hidraw nodes, so the listener rescans instead of keeping
  a fixed path. No receiver-specific code is added; the source key is
  `HID_UNIQ` (or `HID_NAME` when empty) plus the report's device index.
- Bug reports about a device's HID++ notifications still go upstream when
  they belong to OpenLogi's requests; the plugin only observes what the
  keyboard sends on its own.
