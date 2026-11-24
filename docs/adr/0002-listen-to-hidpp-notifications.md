# Listen to HID++ reports read-only; requests stay with OpenLogi

Issue #4 found that a backlight key on the MX Keys Mini never reaches the
input layer: the keyboard changes the light itself and sends an unsolicited
HID++ long report (`0x11`, function 0, software id 0) on its hidraw node,
before OpenLogi's backlight card opens. Only OpenLogi's Agent receives that
report today, so the plugin used to learn of a press when the card appeared
and then paid for a `openlogi backlight … status` read plus a 300 ms poll.
The same capture showed the report carries the number of levels and the new
level, and that the node is readable by the logged-in user through OpenLogi's
udev `uaccess` tag. It also showed the feature index is per device and cannot
be asked for without sending a request. Follow-up item 6 found the same node
also carries the Device's answers to OpenLogi's own requests: a
`openlogi backlight … status` read draws a function 2 answer whose payload is
the same levels-and-level pair. Listening to that answer lets the plugin learn
the backlight before the first press.

ADR 0001 says the plugin never speaks HID++ itself. This ADR amends that
sentence for one narrow case.

## Decision

The plugin may open a Logitech hidraw node read-only (`O_RDONLY`) and read its
HID++ long reports: both the unsolicited notifications and the Device's
answers to OpenLogi's requests. It may not write to the node, and it may not
send a HID++ request. Every read that needs a request and every change stays
with OpenLogi, exactly as ADR 0001 says.

A long-running `openlogi-bridge watch` finds the Logitech nodes through sysfs
(`HID_ID` vendor `046D`), reads them with `select`, rescans every few seconds
and after a node errors or disappears, and prints one JSON line per long
report, marked `answer: true` for an answer and `false` for a notification.
Short reports print nothing. The bridge exits quietly when no node is
readable; the card-opening read from #3 then keeps working.

The plugin does not hard-code the backlight feature index. At start, or when
a Device with the backlight Capability comes online, it runs one backlight
read through OpenLogi. The function 2 answer inside that read, whose first
payload bytes equal the read's levels and level, marks the source and feature
index as the backlight; the read itself shows no OSD. The pair is provisional
until the first notification from it carries the same number of levels, which
confirms it (a different number drops it and leaves the card-opening read as
the fallback). When OpenLogi's card opens before any pair is learned, today's
read does the same learning from the newest kept notification. A later
notification from a learned pair shows the Omarchy OSD at once, with its
level clamped to the learned steps. Learned pairs live only in memory while
the shell runs.

## Consequences

- The OSD for a backlight key no longer waits for OpenLogi's card or a read,
  including the first press after the shell starts: the start-up learning
  read teaches the pair from the keyboard's answer before that press.
- The listener is additive. Without a readable node, a learned pair or a
  running listener, the card-opening read and the 300 ms poll behave as they
  did before this decision (#3).
- Tests cover that the listener opens nodes read-only, that notifications and
  answers print with the answer field, and that short reports print nothing.
- Reconnects renumber hidraw nodes, so the listener rescans instead of keeping
  a fixed path. No receiver-specific code is added; the source key is
  `HID_UNIQ` (or `HID_NAME` when empty) plus the report's device index.
- Bug reports about a device's HID++ reports still go upstream when they
  belong to OpenLogi's requests; the plugin only observes them read-only.
