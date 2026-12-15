import QtQuick
import QtTest
import "../Model.js" as Model

TestCase {
  name: "LogitechPanelModel"

  // A translator that shows which key was used and keeps the placeholders.
  function t(key) {
    var templates = {
      "device.batteryLine": "%1 — %2%",
      "device.offlineLine": "%1 — offline",
      "channel.empty": "%1 · empty",
      "channel.named": "%1 · %2",
      "channel.paired": "%1 · paired"
    }
    return templates[key] || key
  }

  function keyboard(extra) {
    var device = {
      id: "direct 046d:b369", name: "MX Keys Mini", kind: "keyboard", online: true,
      battery: { percentage: 100, status: "discharging" },
      capabilities: { backlight: true, fn_lock: true, easy_switch: true }
    }
    for (const key in extra) device[key] = extra[key]
    return device
  }

  function snapOf(devices) {
    return { blocker: null, inventory: "ready", devices: devices }
  }

  function test_bar_shows_the_lowest_online_battery() {
    var mouse = keyboard({ id: "m", name: "MX Master 3S", kind: "mouse", battery: { percentage: 40, status: "discharging" } })
    var asleep = keyboard({ id: "k", name: "K380", online: false, battery: { percentage: 3, status: "discharging" } })
    var snap = snapOf([keyboard(), mouse, asleep])
    compare(Model.barView(snap, true), { glyph: "\u{F037D}", label: "40%", active: false, dimmed: false })
    compare(Model.barView(snap, false), { glyph: "\u{F037D}", label: "", active: false, dimmed: false })
  }

  function test_low_battery_is_highlighted_only_while_discharging() {
    var low = snapOf([keyboard({ battery: { percentage: 15, status: "discharging" } })])
    compare(Model.barView(low, true).active, true)
    var charging = snapOf([keyboard({ battery: { percentage: 10, status: "charging" } })])
    compare(Model.barView(charging, true), { glyph: "\u{F030C}", label: "\u{F140B} 10%", active: false, dimmed: false })
    compare(Model.barView(charging, false), { glyph: "\u{F030C}", label: "\u{F140B}", active: false, dimmed: false })
    var fine = snapOf([keyboard({ battery: { percentage: 16, status: "discharging" } })])
    compare(Model.barView(fine, true).active, false)
  }

  function test_numbers_go_through_the_language_formatter() {
    var snap = snapOf([keyboard({ battery: { percentage: 42, status: "discharging" } })])
    compare(Model.barView(snap, true, function(n) { return "٤٢" }), { glyph: "\u{F030C}", label: "٤٢%", active: false, dimmed: false })
  }

  function test_phases_before_devices_show() {
    compare(Model.phase(null), "starting")
    compare(Model.phase({ blocker: null, inventory: "loading", devices: [] }), "searching")
    compare(Model.phase({ blocker: null, inventory: "ready", devices: [] }), "none")
    compare(Model.phase({ blocker: "agent", inventory: "", devices: [] }), "agent")
    compare(Model.phase(snapOf([keyboard()])), "ready")
  }

  function test_a_blocker_shows_the_alert_and_only_itself_in_the_tooltip() {
    var snap = { blocker: "solaar", inventory: "", devices: [] }
    compare(Model.barView(snap, true), { glyph: "\u{F0026}", label: "", active: true, dimmed: false })
    compare(Model.tooltip(snap, t), "phase.solaar.title")
    verify(Model.FIXES.solaar.indexOf("solaar") >= 0)
  }

  function test_waiting_and_all_offline_dim_the_icon() {
    compare(Model.barView(null, true).dimmed, true)
    compare(Model.barView({ blocker: null, inventory: "loading", devices: [] }, true).dimmed, true)
    var asleep = snapOf([keyboard({ online: false })])
    compare(Model.barView(asleep, true), { glyph: "\u{F030C}", label: "", active: false, dimmed: true })
  }

  function test_an_online_device_without_a_level_does_not_dim_the_icon() {
    var mute = keyboard({ name: "MX Master 3S", kind: "mouse", battery: { status: "unknown" } })
    compare(Model.barView(snapOf([mute]), true), { glyph: "\u{F037D}", label: "", active: false, dimmed: false })
    var asleep = keyboard({ id: "k", name: "K380", online: false })
    compare(Model.barView(snapOf([mute, asleep]), true).dimmed, false)
  }

  function test_tooltip_has_one_line_per_device() {
    var asleep = keyboard({ id: "k", name: "K380", online: false })
    compare(Model.tooltip(snapOf([keyboard(), asleep]), t), "MX Keys Mini — 100%\nK380 — offline")
  }

  function test_snapshot_parsing_sorts_and_rejects_garbage() {
    var text = JSON.stringify({ blocker: null, inventory: "ready", devices: [
      keyboard({ id: "z", name: "Zeta", online: false }), keyboard({ id: "b", name: "Beta" }), keyboard({ id: "a", name: "Alpha" })] })
    compare(Model.parseSnapshot(text).devices.map(function(d) { return d.name }), ["Alpha", "Beta", "Zeta"])
    compare(Model.parseSnapshot("not json").blocker, "bridge")
    compare(Model.parseSnapshot(JSON.stringify({ blocker: "weird", devices: [] })).blocker, "bridge")
    compare(Model.parseSnapshot(JSON.stringify({ blocker: "agent", devices: [] })).blocker, "agent")
  }

  function test_warnings_fire_once_per_threshold_per_discharge() {
    var at = function(percentage, status) { return [keyboard({ battery: { percentage: percentage, status: status || "discharging" } })] }
    var step = Model.warnings({}, at(16))
    compare(step.notify, [])
    step = Model.warnings(step.memory, at(15))
    compare(step.notify.map(function(n) { return n.threshold }), [15])
    step = Model.warnings(step.memory, at(12))
    compare(step.notify, [])
    step = Model.warnings(step.memory, at(5))
    compare(step.notify.map(function(n) { return n.threshold }), [5])
    step = Model.warnings(step.memory, at(4))
    compare(step.notify, [])
    // Charging starts a new discharge.
    step = Model.warnings(step.memory, at(6, "charging"))
    step = Model.warnings(step.memory, at(14))
    compare(step.notify.map(function(n) { return n.threshold }), [15])
  }

  function test_a_device_found_already_critical_gets_one_warning() {
    var step = Model.warnings({}, [keyboard({ battery: { percentage: 3, status: "discharging" } })])
    compare(step.notify.length, 1)
    compare(step.notify[0].threshold, 5)
    compare(Model.warnings(step.memory, [keyboard({ battery: { percentage: 3, status: "discharging" } })]).notify, [])
  }

  function test_an_offline_device_keeps_its_warnings() {
    var step = Model.warnings({}, [keyboard({ battery: { percentage: 10, status: "discharging" } })])
    step = Model.warnings(step.memory, [keyboard({ online: false })])
    step = Model.warnings(step.memory, [keyboard({ battery: { percentage: 10, status: "discharging" } })])
    compare(step.notify, [])
  }

  function test_small_bounces_and_unknown_status_do_not_warn_twice() {
    var at = function(percentage, status) { return [keyboard({ battery: { percentage: percentage, status: status || "discharging" } })] }
    var step = Model.warnings({}, at(15))
    compare(step.notify.length, 1)
    step = Model.warnings(step.memory, at(16))
    step = Model.warnings(step.memory, at(15))
    compare(step.notify, [])
    step = Model.warnings(step.memory, at(15, "unknown"))
    step = Model.warnings(step.memory, at(14))
    compare(step.notify, [])
  }

  function test_the_warning_memory_follows_the_name_not_the_id() {
    var at = function(id) { return [keyboard({ id: id, battery: { percentage: 12, status: "discharging" } })] }
    var step = Model.warnings({}, at("id-a"))
    compare(step.notify.length, 1)
    step = Model.warnings(step.memory, at("id-b"))
    compare(step.notify, [])
  }

  function test_charging_or_recovering_past_twenty_starts_a_new_discharge() {
    var at = function(percentage, status) { return [keyboard({ battery: { percentage: percentage, status: status || "discharging" } })] }
    var step = Model.warnings({}, at(14))
    compare(step.notify.length, 1)
    step = Model.warnings(step.memory, at(14, "charging"))
    step = Model.warnings(step.memory, at(14))
    compare(step.notify.map(function(n) { return n.threshold }), [15])
    step = Model.warnings(step.memory, at(21))
    step = Model.warnings(step.memory, at(14))
    compare(step.notify.map(function(n) { return n.threshold }), [15])
  }

  function test_names_reach_notifications_as_plain_text() {
    compare(Model.escapeMarkup("<img src=\"https://example.invalid/t\"> & 'x'"),
      "&lt;img src=&quot;https://example.invalid/t&quot;&gt; &amp; &#39;x&#39;")
  }

  function test_fill_keeps_placeholders_it_has_no_value_for() {
    compare(Model.fill("%2 then %1, %3", ["a", "b"]), "b then a, %3")
    compare(Model.fill("%1", ["%2"]), "%2")
  }

  function test_level_is_editable_only_when_on_and_not_automatic() {
    var light = { on: true, auto: true, level: 2, levels: 8, offers: ["on/off", "auto", "level"] }
    verify(!Model.levelEditable(keyboard({ backlight: light })))
    verify(Model.levelEditable(Model.withChange(keyboard({ backlight: light }), "backlight", "auto:off")))
    verify(!Model.levelEditable(Model.withChange(keyboard({ backlight: light }), "backlight", "off")))
    verify(!Model.levelEditable(keyboard({ backlight: { on: true, auto: false, level: 2, levels: 8, offers: ["on/off"] } })))
  }

  // A Repeater hands modelData's arrays to QML as Qt lists, which fail
  // Array.isArray; offers() must take anything with a length.
  function test_offers_reads_array_like_lists() {
    var qtList = { length: 2, 0: "on/off", 1: "level" }
    verify(Model.offers(keyboard({ backlight: { on: true, auto: false, level: 1, levels: 8, offers: qtList } }), "level"))
    verify(!Model.offers(keyboard({ backlight: { on: true, auto: false, level: 1, levels: 8, offers: qtList } }), "auto"))
    verify(!Model.offers(keyboard({}), "level"))
  }

  function test_changes_predict_the_new_state_without_touching_the_original() {
    var device = keyboard({ fn_lock: false, backlight: { on: true, auto: true, level: 2, levels: 8, offers: [] } })
    var next = Model.withChange(device, "backlight", "level:5")
    compare([next.backlight.level, next.backlight.auto], [5, false])
    compare(device.backlight.level, 2)
    compare(Model.withChange(device, "fn-lock", "on").fn_lock, true)
    var snap = Model.replaceDevice(snapOf([device]), next)
    compare(Model.findDevice(snap, device.id).backlight.level, 5)
  }

  function test_change_errors() {
    compare(Model.changeError('{"ok": true}', t), "")
    compare(Model.changeError('{"ok": false, "error": "device-gone"}', t), "change.device-gone")
    compare(Model.changeError('{"ok": false, "error": "the keyboard does not offer backlight level 9"}', t),
      "the keyboard does not offer backlight level 9")
    compare(Model.changeError("", t), "change.failed")
  }

  function test_channel_labels() {
    compare(Model.channelLabel({ channel: 1, paired: true, name: "omarchy" }, t), "1 · omarchy")
    compare(Model.channelLabel({ channel: 2, paired: true, name: "" }, t), "2 · paired")
    compare(Model.channelLabel({ channel: 3, paired: false, name: "" }, t), "3 · empty")
  }

  // The Capability details a snapshot read with --details brings.
  function details() {
    return {
      backlight: { on: true, auto: false, level: 2, levels: 8, offers: ["on/off", "auto", "level"] },
      fn_lock: true,
      easy_switch: { channel: 1, channels: [{ channel: 1, paired: true, name: "omarchy" }] }
    }
  }

  // The plain poll reads no details; the ones the last detailed read brought
  // are carried over so the panel does not shrink while open.
  function test_a_plain_snapshot_keeps_the_last_known_details() {
    var detailed = snapOf([keyboard(details())])
    var plain = snapOf([keyboard()])
    var next = Model.keepDetails(detailed, plain)
    compare(next.devices[0].backlight.level, 2)
    compare(next.devices[0].fn_lock, true)
    compare(next.devices[0].easy_switch.channels[0].name, "omarchy")
    compare(next.inventory, "ready")
    // keepDetails is pure: the snapshot passed in is not filled in place.
    verify(plain.devices[0].backlight === undefined)
    verify(plain.devices[0].fn_lock === undefined)
  }

  function test_a_detailed_snapshot_replaces_the_details() {
    var previous = snapOf([keyboard(details())])
    var fresh = details()
    fresh.backlight.level = 7
    fresh.fn_lock = false
    var next = Model.keepDetails(previous, snapOf([keyboard(fresh)]))
    compare(next.devices[0].backlight.level, 7)
    compare(next.devices[0].fn_lock, false)
  }

  // Ids are route ids that change on reconnect (docs/adr/0001); the name is
  // what tells the same Device apart.
  function test_kept_details_follow_the_name_not_the_id() {
    var previous = snapOf([keyboard(Object.assign(details(), { id: "id-a" }))])
    var plain = snapOf([keyboard({ id: "id-b" })])
    compare(Model.keepDetails(previous, plain).devices[0].fn_lock, true)
  }

  function test_a_device_new_in_the_plain_snapshot_gets_no_details() {
    var previous = snapOf([keyboard(details())])
    var plain = snapOf([keyboard(), keyboard({ id: "m", name: "MX Master 3S", kind: "mouse" })])
    var next = Model.keepDetails(previous, plain)
    var mouse = Model.findDevice(next, "m")
    verify(mouse.backlight === undefined)
    verify(mouse.fn_lock === undefined)
    verify(mouse.easy_switch === undefined)
  }

  function test_a_blocker_snapshot_keeps_no_devices() {
    var previous = snapOf([keyboard(details())])
    var blocked = { blocker: "agent", inventory: "", devices: [] }
    var next = Model.keepDetails(previous, blocked)
    compare(next.blocker, "agent")
    compare(next.devices, [])
  }

  // The text the bridge prints for one snapshot.
  function snapshotText(devices, extra) {
    var raw = { blocker: null, inventory: "ready", devices: devices }
    for (const key in extra) raw[key] = extra[key]
    return JSON.stringify(raw)
  }

  // A detailed read answers for itself: a Device the Agent no longer reports
  // a backlight Capability for drops the one the last read kept, so the panel
  // stops offering a control the Device does not have.
  function test_a_detailed_read_drops_details_the_device_no_longer_reports() {
    var previous = snapOf([keyboard(details())])
    var text = snapshotText([keyboard()])
    var result = Model.applySnapshot(previous, text, true)
    verify(result.snap.devices[0].backlight === undefined)
    verify(result.snap.devices[0].fn_lock === undefined)
    verify(result.snap.devices[0].easy_switch === undefined)
    compare(result.hasDetails, true)
  }

  // A plain read carries no Capability details, so applySnapshot keeps what
  // the last detailed read brought.
  function test_a_plain_read_keeps_the_last_known_details() {
    var previous = snapOf([keyboard(details())])
    var text = snapshotText([keyboard()])
    var result = Model.applySnapshot(previous, text, false)
    compare(result.snap.devices[0].backlight.level, 2)
    compare(result.snap.devices[0].fn_lock, true)
    compare(result.hasDetails, true)
  }

  // hasDetails says whether this answer let the panel stop asking for
  // details: only a snapshot that lists Devices counts. A Blocker or an
  // inventory still loading keeps the detailed reads coming.
  function test_has_details_only_when_devices_land() {
    var blocked = Model.applySnapshot(null, JSON.stringify({ blocker: "agent", inventory: "", devices: [] }), true)
    compare(blocked.hasDetails, false)
    var loading = Model.applySnapshot(null, snapshotText([], { inventory: "loading" }), true)
    compare(loading.hasDetails, false)
    var ready = Model.applySnapshot(null, snapshotText([keyboard()]), false)
    compare(ready.hasDetails, true)
  }

  // The panel reads the Capability details while it is open, and until one
  // snapshot with Devices has landed so the first open does not wait.
  function test_reads_details_while_open_or_until_devices_land() {
    compare(Model.readsDetails(true, true), true)
    compare(Model.readsDetails(true, false), true)
    compare(Model.readsDetails(false, true), false)
    compare(Model.readsDetails(false, false), true)
  }

  // A detail read that fails with a known bridge code shows its sentence, not the code.
  function test_detail_errors_translate_known_codes() {
    compare(Model.detailError("ambiguous-name", t), "change.ambiguous-name")
    compare(Model.detailError("timed out", function(key) { return key === "detail.error" ? "Could not read this: %1" : key }),
      "Could not read this: timed out")
  }

  function lightDevice(name, level, levels, on, extra) {
    return keyboard(Object.assign({
      id: String(name), name: String(name),
      backlight: { on: on !== false, auto: false, level: level, levels: levels, offers: ["level"] }
    }, extra || {}))
  }

  // `levels` is 8 for OpenLogi's `level=7/7`: the levels count from 0. The OSD
  // bar has one step per level and reads `<level> / <max>`, as OpenLogi's own
  // card does; off is level 0.
  function test_osd_payload_shows_the_level_as_a_fraction() {
    compare(Model.osdPayload({ on: true, level: 2, levels: 8 }), {
      icon: "keyboard", message: "", value: "2", max: "7", progressText: "2 / 7", duration: "" })
    compare(Model.osdPayload({ on: true, level: 7, levels: 8 }).value, "7")
    compare(Model.osdPayload({ on: true, level: 0, levels: 8 }).progressText, "0 / 7")
    compare(Model.osdPayload({ on: false, level: 3, levels: 8 }), {
      icon: "keyboard", message: "", value: "0", max: "7", progressText: "0 / 7", duration: "" })
    // A level outside the range is clamped to a step the bar has.
    compare(Model.osdPayload({ on: true, level: 9, levels: 8 }).progressText, "7 / 7")
    compare(Model.osdPayload({ on: true, level: 2, levels: 0 }).progressText, "0 / 0")
    compare(Model.osdPayload(null), {
      icon: "keyboard", message: "", value: "0", max: "0", progressText: "0 / 0", duration: "" })
  }

  // The OSD parses value and max with parseInt, so they stay plain digits;
  // only the readout goes through the language formatter.
  function test_osd_payload_formats_only_the_readout() {
    var format = function(n) { return "«" + n + "»" }
    compare(Model.osdPayload({ on: true, level: 2, levels: 8 }, format), {
      icon: "keyboard", message: "", value: "2", max: "7", progressText: "«2» / «7»", duration: "" })
    var digits = "٠١٢٣٤٥٦٧٨٩"
    var payload = Model.osdPayload({ on: true, level: 2, levels: 8 }, function(n) { return digits[n] })
    compare([payload.value, payload.max, payload.progressText], ["2", "7", "٢ / ٧"])
  }

  function test_osd_shows_the_device_whose_level_changed() {
    var a = lightDevice("MX Keys Mini", 2, 8, true)
    var b = lightDevice("MX Keys", 4, 8, true)
    var previous = { "MX Keys Mini": { on: true, level: 2 }, "MX Keys": { on: true, level: 3 } }
    var decision = Model.osdDevice(previous, [a, b])
    compare(decision.device.name, "MX Keys")
    compare(decision.changed, true)
    // Nothing changed: the first Device is still the answer, but not a new show.
    previous["MX Keys"] = { on: true, level: 4 }
    decision = Model.osdDevice(previous, [a, b])
    compare(decision.device.name, "MX Keys Mini")
    compare(decision.changed, false)
  }

  // A new window opening always shows, but still picks the Device that
  // changed since the last read, so a press on the second keyboard is right.
  function test_osd_force_show_prefers_the_device_that_changed() {
    var a = lightDevice("MX Keys Mini", 2, 8, true)
    var b = lightDevice("MX Keys", 3, 8, true)
    var previous = { "MX Keys Mini": { on: true, level: 2 }, "MX Keys": { on: true, level: 2 } }
    var decision = Model.osdDevice(previous, [a, b], true)
    compare(decision.device.name, "MX Keys")
    compare(decision.changed, true)
    var current = { "MX Keys Mini": { on: true, level: 2 }, "MX Keys": { on: true, level: 3 } }
    decision = Model.osdDevice(current, [a, b], true)
    compare(decision.device.name, "MX Keys Mini")
    compare(decision.changed, true)
    compare(Model.osdDevice(current, [a, b], false).changed, false)
  }

  function test_osd_first_read_always_shows_and_ignores_ineligible_devices() {
    var asleep = lightDevice("Sleeping", 3, 8, true, { online: false })
    var noCapability = lightDevice("Mouse", 3, 8, true, { capabilities: { backlight: false } })
    var first = Model.osdDevice(null, [asleep, noCapability, lightDevice("MX Keys Mini", 1, 8, true)])
    compare(first.device.name, "MX Keys Mini")
    compare(first.changed, true)
    compare(Model.osdDevice(null, [asleep]), { device: null, changed: false })
  }

  function test_osd_memory_follows_the_name_and_the_on_state() {
    var memory = Model.osdMemory([lightDevice("MX Keys Mini", 3, 8, false)])
    compare(memory, { "MX Keys Mini": { on: false, level: 3 } })
    var decision = Model.osdDevice(memory, [lightDevice("MX Keys Mini", 3, 8, true)])
    compare(decision.changed, true)
    compare(Model.osdPayload(decision.device.backlight).value, "3")
  }

  function test_parse_backlights_matches_the_bridge_answer_and_rejects_garbage() {
    // The shape `openlogi-bridge backlights` prints.
    var text = JSON.stringify({ blocker: null, devices: [
      { id: "k", name: "MX Keys Mini", online: true, capabilities: { backlight: true },
        backlight: { on: true, level: 2, levels: 8 } }, { id: "x" }] })
    var parsed = Model.parseBacklights(text)
    compare(parsed.devices.length, 1)
    compare(Model.osdPayload(Model.osdDevice(null, parsed.devices).device.backlight).value, "2")
    compare(Model.parseBacklights("not json"), null)
    compare(Model.parseBacklights(JSON.stringify({ devices: [] })).blocker, null)
  }

  // The names the OSD read asks the bridge for, from the last snapshot: only
  // online Devices with the backlight Capability, and none another online
  // Device's name also matches (the bridge's ambiguous_name rule).
  function test_osd_names_pick_the_online_backlight_devices() {
    var snap = snapOf([
      lightDevice("MX Keys Mini", 2, 8, true),
      lightDevice("Asleep", 2, 8, true, { online: false }),
      lightDevice("Mouse", 2, 8, true, { capabilities: { backlight: false } })
    ])
    compare(Model.osdDeviceNames(snap), ["MX Keys Mini"])
    compare(Model.osdDeviceNames(null), [])
    compare(Model.osdDeviceNames(snapOf([])), [])
  }

  // One line from `openlogi-bridge watch`, as Service hands it to the rules.
  function notification(source, feature, payload, at, fn, isAnswer) {
    return {
      source: source || "e4:5f:01:00:00:00:255", feature: feature === undefined ? 11 : feature,
      function: fn === undefined ? 0 : fn, payload: payload || [8, 2, 4, 0],
      at: at === undefined ? 1000 : at, answer: isAnswer === true
    }
  }

  function test_a_notification_is_learned_from_the_newest_matching_one() {
    var notes = [
      notification("bt", 11, [8, 2], 100),
      notification("bt", 11, [8, 3], 200),
      notification("bt", 11, [8, 3], 300, 1)
    ]
    compare(Model.learnBacklight(notes, { on: true, level: 3, levels: 8 }),
      { source: "bt", feature: 11, levels: 8, at: 200, confirmed: true })
    // Off is level 0, and learning still marks the pair.
    compare(Model.learnBacklight([notification("bt", 11, [8, 0], 400)], { on: false, level: 0, levels: 8 }),
      { source: "bt", feature: 11, levels: 8, at: 400, confirmed: true })
  }

  function test_learning_needs_the_same_levels_and_level_and_a_notification() {
    var notes = [
      notification("bt", 11, [7, 3], 100),
      notification("bt", 11, [8, 2], 200),
      notification("bt", 11, [8, 3], 300, 1)
    ]
    compare(Model.learnBacklight(notes, { on: true, level: 3, levels: 8 }), null)
    // The older notification did match its own levels and level.
    compare(Model.learnBacklight(notes, { on: true, level: 3, levels: 7 }),
      { source: "bt", feature: 11, levels: 7, at: 100, confirmed: true })
    compare(Model.learnBacklight(notes, null), null)
    compare(Model.learnBacklight(notes, { level: 3, levels: 0 }), null)
  }

  function test_an_answer_inside_the_learning_read_marks_the_pair() {
    var notes = [
      notification("bt", 11, [8, 2], 100, 2, true),
      notification("bt", 11, [8, 2], 200, 2, true)
    ]
    compare(Model.learnBacklightFromAnswer(notes, { level: 2, levels: 8 }, 90, 210),
      { source: "bt", feature: 11, levels: 8, at: 200, confirmed: false, fromAnswer: true })
    // The answer must carry the read's levels and level, function 2, and land
    // inside the read (plus the margin); a notification is not an answer.
    compare(Model.learnBacklightFromAnswer([notification("bt", 11, [8, 3], 200, 2, true)],
      { level: 2, levels: 8 }, 90, 210), null)
    compare(Model.learnBacklightFromAnswer([notification("bt", 11, [8, 2], 200)],
      { level: 2, levels: 8 }, 90, 210), null)
    compare(Model.learnBacklightFromAnswer([notification("bt", 11, [8, 2], 200, 1, true)],
      { level: 2, levels: 8 }, 90, 210), null)
    compare(Model.learnBacklightFromAnswer([notification("bt", 11, [8, 2], 900, 2, true)],
      { level: 2, levels: 8 }, 100, 200, 100), null)
    // A small margin accepts an answer that lands just outside the read.
    compare(Model.learnBacklightFromAnswer([notification("bt", 11, [8, 2], 450, 2, true)],
      { level: 2, levels: 8 }, 500, 600, 100).source, "bt")
    // Real millisecond timestamps are far past 2^31; the window still works.
    var now = Date.now()
    compare(Model.learnBacklightFromAnswer([notification("bt", 11, [8, 2], now, 2, true)],
      { level: 2, levels: 8 }, now - 50, now, 0).source, "bt")
    compare(Model.learnBacklightFromAnswer([notification("bt", 11, [8, 2], now - 1000, 2, true)],
      { level: 2, levels: 8 }, now - 50, now, 0), null)
  }

  function test_the_first_notification_confirms_or_replaces_an_answer_pair() {
    var learned = { source: "bt", feature: 11, levels: 8, at: 1000, confirmed: false, fromAnswer: true }
    var matching = notification("bt", 11, [8, 5], 1200)
    var confirmed = Model.confirmBacklight(learned, [matching])
    compare(confirmed.learned, { source: "bt", feature: 11, levels: 8, at: 1000, confirmed: true, fromAnswer: true })
    compare(confirmed.notification, matching)
    // The first notification from the pair with another level count replaces
    // the provisional pair: the caller drops it and waits for the fallback.
    compare(Model.confirmBacklight(learned, [notification("bt", 11, [7, 5], 1200)]),
      { learned: null, notification: null })
    // Answers and other pairs do not confirm it; a card-opening pair is
    // already confirmed.
    compare(Model.confirmBacklight(learned, [notification("bt", 11, [8, 5], 1200, 2, true)]).learned, learned)
    compare(Model.confirmBacklight(learned, [notification("other", 11, [8, 5], 1200)]).learned, learned)
    compare(Model.confirmBacklight(learned, [notification("bt", 11, [8, 5], 900)]).learned, learned)
    compare(Model.confirmBacklight({ source: "bt", feature: 11, levels: 8, at: 1, confirmed: true },
      [matching]), { learned: { source: "bt", feature: 11, levels: 8, at: 1, confirmed: true }, notification: null })
  }

  function test_a_pair_learned_from_an_answer_shows_the_first_notification_level() {
    var learned = { source: "bt", feature: 11, levels: 8, at: 1000, confirmed: false, fromAnswer: true }
    compare(Model.notificationBacklight(learned, notification("bt", 11, [8, 0], 1200)),
      { on: false, level: 0, levels: 8 })
    compare(Model.notificationBacklight(learned, notification("bt", 11, [8, 6], 1200)),
      { on: true, level: 6, levels: 8 })
  }

  function test_a_later_learned_notification_shows_the_level_at_once() {
    var learned = { source: "bt", feature: 11, levels: 8, at: 200 }
    var now = Model.notificationBacklight(learned, notification("bt", 11, [8, 5], 300))
    compare(now, { on: true, level: 5, levels: 8 })
    compare(Model.osdPayload(now).progressText, "5 / 7")
    compare(Model.notificationBacklight(learned, notification("bt", 11, [8, 0], 300)),
      { on: false, level: 0, levels: 8 })
    compare(Model.osdPayload(Model.notificationBacklight(learned, notification("bt", 11, [8, 0], 300))).progressText,
      "0 / 7")
  }

  function test_a_learned_notification_is_ignored_when_it_does_not_match_or_is_older() {
    var learned = { source: "bt", feature: 11, levels: 8, at: 200 }
    // The same press that taught the pair is not shown twice.
    compare(Model.notificationBacklight(learned, notification("bt", 11, [8, 5], 200)), null)
    compare(Model.notificationBacklight(learned, notification("other", 11, [8, 5], 300)), null)
    compare(Model.notificationBacklight(learned, notification("bt", 12, [8, 5], 300)), null)
    compare(Model.notificationBacklight(learned, notification("bt", 11, [7, 5], 300)), null)
    compare(Model.notificationBacklight(learned, notification("bt", 11, [8, 5], 300, 1)), null)
    compare(Model.notificationBacklight(null, notification("bt", 11, [8, 5], 300)), null)
    // A level past the learned steps is clamped to the last one the bar has.
    compare(Model.notificationBacklight(learned, notification("bt", 11, [8, 99], 300)).level, 7)
  }

  function test_kept_reports_expire_after_the_window() {
    var notes = Model.addReport([], notification("bt", 11, [8, 2]), 1000)
    notes = Model.addReport(notes, notification("bt", 11, [8, 3], 2000), 2000)
    compare(notes.map(function(n) { return n.at }), [1000, 2000])
    compare(Model.keepReports(notes, 3000).map(function(n) { return n.at }), [2000])
    compare(Model.keepReports(notes, 4000).length, 0)
  }

  function test_the_card_opening_skips_its_read_only_for_a_recent_learned_pair() {
    var learned = { source: "bt", feature: 11, levels: 8, at: 1000 }
    var notes = [notification("bt", 11, [8, 4], 2000)]
    compare(Model.hasRecentNotification(notes, learned, 2500), true)
    compare(Model.hasRecentNotification(notes, learned, 4000), false)
    compare(Model.hasRecentNotification(notes, null, 2500), false)
    compare(Model.hasRecentNotification([notification("bt", 12, [8, 4], 2000)], learned, 2500), false)
    compare(Model.hasRecentNotification([notification("bt", 11, [7, 4], 2000)], learned, 2500), false)
    // A newer note from the pair with another level count makes the read win.
    compare(Model.hasRecentNotification([
      notification("bt", 11, [8, 4], 2000), notification("bt", 11, [7, 4], 2200)], learned, 2500), false)
  }

  function test_listener_lines_are_typed_and_rejected_when_malformed() {
    var line = JSON.stringify({
      source: "e4:5f:01:00:00:00:255", feature: 11, function: 0,
      payload: [8, 5, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    })
    compare(Model.parseReport(line), {
      source: "e4:5f:01:00:00:00:255", feature: 11, function: 0, answer: false,
      payload: [8, 5, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    })
    var answer = JSON.stringify({
      source: "e4:5f:01:00:00:00:255", feature: 11, function: 2, answer: true,
      payload: [8, 2, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    })
    compare(Model.parseReport(answer).answer, true)
    compare(Model.parseReport("not json"), null)
    compare(Model.parseReport(JSON.stringify({ source: "", feature: 11, function: 0, payload: [8, 5] })), null)
    compare(Model.parseReport(JSON.stringify({ source: "x", feature: 11, function: 0, payload: [8] })), null)
    compare(Model.parseReport(JSON.stringify({ source: "x", feature: 11, function: 0, payload: [8, 300] })), null)
    compare(Model.parseReport(JSON.stringify({ source: "x", feature: "11", function: 0, payload: [8, 5] })), null)
  }

  function test_osd_names_skip_a_name_two_listed_devices_share() {
    // Two listed Devices with the same name: `openlogi backlight --device`
    // could hit either, so that name is not passed. The unambiguous third
    // Device is still read.
    var snap = snapOf([
      lightDevice("MX Keys", 2, 8, true),
      lightDevice("MX Keys", 3, 8, true, { id: "second" }),
      lightDevice("MX Keys Mini", 4, 8, true)
    ])
    compare(Model.osdDeviceNames(snap), ["MX Keys Mini"])
    // The rule is the bridge's: a name another online Device's name contains
    // is ambiguous, not the other way round. Only "MX Keys" matches both.
    var prefix = snapOf([lightDevice("MX Keys Mini", 2, 8, true), lightDevice("MX Keys", 2, 8, true)])
    compare(Model.osdDeviceNames(prefix), ["MX Keys Mini"])
    compare(Model.osdDeviceNames(snapOf([
      lightDevice("MX Keys Mini", 2, 8, true), lightDevice("MX Mechanical", 2, 8, true)])),
      ["MX Keys Mini", "MX Mechanical"])
  }
}
