.pragma library

// Rules for the bar entry and the panel, kept out of QML so tests/tst_model.qml
// can reach them. Words follow GLOSSARY.md. Every function that produces text
// takes `t`, the plugin's translator (key -> template), so the same rules serve
// every language; templates are filled with fill(), never glued together.

var LOW = 15
var CRITICAL = 5
// A charge back above this starts a new discharge for the warnings.
var HYSTERESIS = 20
var GLYPH = { keyboard: "\u{F030C}", mouse: "\u{F037D}", other: "\u{F030C}" }
var GLYPH_CHARGING = "\u{F140B}"
var GLYPH_ALERT = "\u{F0026}"
var BLOCKERS = ["missing", "agent", "solaar", "incompatible", "bridge"]
// The Capability details only `snapshot --details` reads.
var DETAIL_FIELDS = ["backlight", "fn_lock", "easy_switch"]
// The command that clears each Blocker, shown in the panel; null when the
// fix is not one command.
var FIXES = {
  missing: "yay -S openlogi-bin",
  agent: "systemctl --user enable --now openlogi-agent",
  solaar: "systemctl --user disable --now solaar 2>/dev/null; pkill -x solaar",
  incompatible: null,
  bridge: null
}
// The runtime Hyprland rule that hides OpenLogi's Backlight Card. It is named
// so the plugin can disable it on unload without touching a rule the user
// wrote by hand.
var BACKLIGHT_RULE_NAME = "omarchy-logitech-panel-hide-backlight"
var BACKLIGHT_CLASS = "openlogi-backlight-osd"
// One token per shell process, shared by every Service that imports this
// library (the bar creates one per screen). A newer token lets Hyprland drop
// the owners a crashed shell left behind; within one shell it is the same for
// every instance, so the Backlight Card stays hidden until the last one goes.
var SHELL_SESSION = Date.now() * 1000 + Math.floor(Math.random() * 1000)

function fill(template, args) {
  return String(template).replace(/%(\d)/g, function(match, n) {
    var value = args[Number(n) - 1]
    return value === undefined ? match : String(value)
  })
}

// The bridge's output, or a "bridge" Blocker when it is not what the bridge prints.
function parseSnapshot(text) {
  var raw = null
  try { raw = JSON.parse(String(text || "")) } catch (error) { raw = null }
  if (!raw || typeof raw !== "object" || !Array.isArray(raw.devices))
    return { blocker: "bridge", inventory: "", devices: [] }
  var blocker = BLOCKERS.indexOf(raw.blocker) >= 0 ? raw.blocker : null
  if (raw.blocker !== null && blocker === null) blocker = "bridge"
  return { blocker: blocker, inventory: String(raw.inventory || ""), devices: sortDevices(raw.devices) }
}

// Online Devices first, then Offline Devices; by name within each group.
function sortDevices(devices) {
  return devices.slice().sort(function(a, b) {
    if (a.online !== b.online) return a.online ? -1 : 1
    return String(a.name).localeCompare(String(b.name))
  })
}

function hasBattery(device) {
  return device.online && device.battery && typeof device.battery.percentage === "number"
}

// The Device whose charge is the Bar Battery: the lowest among online Devices.
function barBatteryDevice(devices) {
  var lowest = null
  for (var i = 0; i < devices.length; i++) {
    if (!hasBattery(devices[i])) continue
    if (lowest === null || devices[i].battery.percentage < lowest.battery.percentage) lowest = devices[i]
  }
  return lowest
}

function isLow(device) {
  return device !== null && device.battery.status === "discharging" && device.battery.percentage <= LOW
}

// What the panel has to say before it can show Devices: "starting" (no
// snapshot yet), a Blocker, "searching" (OpenLogi has not finished looking),
// "none" (it looked and found nothing), or "ready".
function phase(snap) {
  if (snap === null || snap === undefined) return "starting"
  if (snap.blocker) return snap.blocker
  if (snap.devices.length > 0) return "ready"
  return snap.inventory === "ready" ? "none" : "searching"
}

function isBlocker(phaseName) {
  return BLOCKERS.indexOf(phaseName) >= 0
}

// The bar entry as the shell's icon contract wants it (plugins/bar README,
// "Icon geometry"): `glyph` is the single icon glyph BarIconButton renders,
// `label` the text beside it.
function barView(snap, showPercentage, formatNumber) {
  var format = formatNumber || String
  var current = phase(snap)
  if (isBlocker(current)) return { glyph: GLYPH_ALERT, label: "", active: true, dimmed: false }
  if (current !== "ready") return { glyph: GLYPH.keyboard, label: "", active: false, dimmed: true }
  var device = barBatteryDevice(snap.devices)
  if (device === null) {
    // Online Devices without a level still mean "something is on": show the
    // first one's glyph undimmed; only all-offline dims.
    var online = null
    for (var i = 0; i < snap.devices.length; i++) {
      if (snap.devices[i].online) { online = snap.devices[i]; break }
    }
    var shown = online || snap.devices[0]
    return { glyph: GLYPH[shown.kind] || GLYPH.other, label: "", active: false, dimmed: online === null }
  }
  var label = ""
  if (device.battery.status === "charging") label = GLYPH_CHARGING
  if (showPercentage) label += (label === "" ? "" : " ") + format(device.battery.percentage) + "%"
  return { glyph: GLYPH[device.kind] || GLYPH.other, label: label, active: isLow(device), dimmed: false }
}

// One line per Device, or only the Blocker when there is one.
function tooltip(snap, t, formatNumber) {
  var format = formatNumber || String
  var current = phase(snap)
  if (current !== "ready") return t("phase." + current + ".title")
  return snap.devices.map(function(device) { return deviceLine(device, t, format) }).join("\n")
}

function deviceLine(device, t, formatNumber) {
  var format = formatNumber || String
  if (!device.online) return fill(t("device.offlineLine"), [device.name])
  if (!hasBattery(device)) return device.name
  return fill(t("device.batteryLine"), [device.name, format(device.battery.percentage)])
}

// The battery state under the Device name in the panel.
function batteryNote(device, t) {
  if (!device.online) return t("battery.offline")
  if (!hasBattery(device)) return t("battery.unknown")
  return t("battery." + device.battery.status)
}

// Low Battery Warnings due now, and the memory of which thresholds each
// Device has been warned about in its current discharge, keyed by name
// because ids change on reconnect (docs/adr/0001). Only charging, a full
// battery or a charge back above HYSTERESIS starts a new discharge; an
// "unknown" status and Offline Devices keep what they had, so a keyboard
// that sleeps or bounces around LOW is not warned twice.
function warnings(memory, devices) {
  var next = {}
  var notify = []
  for (var key in memory) next[key] = memory[key].slice()
  for (var i = 0; i < devices.length; i++) {
    var device = devices[i]
    if (!device.online) continue
    var name = String(device.name)
    var battery = device.battery || {}
    var status = battery.status
    var level = typeof battery.percentage === "number" ? battery.percentage : null
    if (status === "charging" || status === "full" || (status === "discharging" && level !== null && level > HYSTERESIS)) {
      delete next[name]
      continue
    }
    if (status !== "discharging" || level === null || level > LOW) continue
    var warned = next[name] || []
    var threshold = level <= CRITICAL ? CRITICAL : LOW
    if (warned.indexOf(threshold) < 0) {
      notify.push({ id: device.id, name: device.name, threshold: threshold, percentage: level })
      warned = warned.concat(threshold === CRITICAL ? [LOW, CRITICAL] : [LOW])
    }
    next[name] = warned
  }
  return { memory: next, notify: notify }
}

// notify-send bodies are read as markup by the notification daemon; Device
// names come from OpenLogi and must reach it as plain text.
function escapeMarkup(text) {
  return String(text).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;").replace(/'/g, "&#39;")
}

// Lists that reach QML through a Repeater's modelData are Qt lists, not JS
// arrays, so this walks anything with a length.
function offers(device, what) {
  var list = device.backlight ? device.backlight.offers : null
  if (!list || typeof list.length !== "number") return false
  for (var i = 0; i < list.length; i++) if (list[i] === what) return true
  return false
}

// The level slider means something only while the backlight is on and the
// ambient-light sensor is not choosing the level.
function levelEditable(device) {
  return offers(device, "level") && device.backlight.on && !device.backlight.auto
}

// The Device as it will look once a change lands, so the panel answers the
// click at once; the next snapshot replaces it either way.
function withChange(device, setting, value) {
  var next = JSON.parse(JSON.stringify(device))
  if (setting === "fn-lock") next.fn_lock = value === "on"
  if (setting === "backlight" && next.backlight) {
    if (value === "on" || value === "off") next.backlight.on = value === "on"
    else if (value === "auto:on" || value === "auto:off") next.backlight.auto = value === "auto:on"
    else if (value.indexOf("level:") === 0) {
      next.backlight.level = Number(value.slice(6))
      next.backlight.auto = false
    }
  }
  return next
}

function replaceDevice(snap, device) {
  if (!snap) return snap
  return {
    blocker: snap.blocker,
    inventory: snap.inventory,
    devices: snap.devices.map(function(d) { return d.id === device.id ? device : d })
  }
}

function findDevice(snap, id) {
  if (!snap) return null
  for (var i = 0; i < snap.devices.length; i++) if (snap.devices[i].id === id) return snap.devices[i]
  return null
}

// A snapshot read without --details carries no Capability details, but the
// panel keeps showing what the last detailed read brought; carrying the
// fields over keeps it from shrinking and growing back while open. Devices
// are matched by name because ids change on reconnect (docs/adr/0001); a
// field the new read already has is fresh and wins over the kept one.
function keepDetails(previous, snap) {
  if (!previous || !snap || snap.blocker || snap.devices.length === 0) return snap
  var byName = {}
  for (var i = 0; i < previous.devices.length; i++) byName[String(previous.devices[i].name)] = previous.devices[i]
  return {
    blocker: snap.blocker,
    inventory: snap.inventory,
    devices: snap.devices.map(function(device) {
      var known = byName[String(device.name)]
      if (!known) return device
      var next = Object.assign({}, device)
      for (var i = 0; i < DETAIL_FIELDS.length; i++) {
        var field = DETAIL_FIELDS[i]
        if (next[field] === undefined && known[field] !== undefined) next[field] = known[field]
      }
      return next
    })
  }
}

// Whether the next snapshot read asks for the Capability details: while the
// panel is open, and until one snapshot with Devices has landed, so the first
// open does not wait for a second detailed read. A Blocker or an inventory
// still loading keeps the detailed reads coming.
function readsDetails(detailed, hasDetails) {
  return detailed || !hasDetails
}

// One snapshot answer from the bridge. `readDetailed` records whether this
// read asked for the Capability details: a detailed read answers for itself,
// so it replaces what was kept; a plain read carries none, so the fields the
// last detailed read brought are kept through keepDetails. `hasDetails` says
// whether this answer lets the reads stop asking for details — only a
// snapshot with no Blocker that lists Devices counts.
function applySnapshot(previous, text, readDetailed) {
  var parsed = parseSnapshot(text)
  return {
    snap: readDetailed ? parsed : keepDetails(previous, parsed),
    hasDetails: !parsed.blocker && parsed.devices.length > 0
  }
}

// `openlogi-bridge backlights`: the online Devices that announce the
// backlight Capability, each with the state the OSD needs. The bridge leaves
// out Devices it cannot read, so a missing one is simply not shown.
function parseBacklights(text) {
  var raw = null
  try { raw = JSON.parse(String(text || "")) } catch (error) { raw = null }
  if (!raw || typeof raw !== "object" || !Array.isArray(raw.devices)) return null
  var devices = []
  for (var i = 0; i < raw.devices.length; i++) {
    var device = raw.devices[i]
    if (!device || typeof device !== "object") continue
    if (typeof device.name !== "string" || !device.backlight || typeof device.backlight !== "object") continue
    devices.push(device)
  }
  return {
    blocker: typeof raw.blocker === "string" && raw.blocker !== "" ? raw.blocker : null,
    devices: devices
  }
}

// The Devices the OSD may show: online and announcing the backlight
// Capability, with a state this code can turn into a level. The bridge
// already filters for the Capability and drops unreadable states; checking
// again keeps a malformed answer from reaching the OSD.
function osdDevices(devices) {
  var result = []
  if (!devices || typeof devices.length !== "number") return result
  for (var i = 0; i < devices.length; i++) {
    var device = devices[i]
    if (!device || device.online !== true) continue
    if (!device.capabilities || device.capabilities.backlight !== true) continue
    var backlight = device.backlight
    if (!backlight || typeof backlight.level !== "number" || typeof backlight.levels !== "number") continue
    if (backlight.levels <= 0) continue
    result.push(device)
  }
  return result
}

// The level the OSD shows, or 0 while the backlight is off. `levels` counts
// the levels from 0 (openlogi-bridge adds one to OpenLogi's highest), so the
// highest is `levels - 1`, as in the panel's slider. A level outside that
// range is clamped rather than shown as a step the bar does not have.
function osdLevel(backlight) {
  if (!backlight || backlight.on !== true) return 0
  if (typeof backlight.level !== "number" || typeof backlight.levels !== "number") return 0
  var highest = Math.floor(backlight.levels) - 1
  if (highest <= 0 || backlight.level < 0) return 0
  return Math.max(0, Math.min(highest, Math.floor(backlight.level)))
}

// The payload Omarchy's OSD plugin takes for the keyboard backlight
// (`/usr/share/omarchy/shell/plugins/osd/Osd.qml`): `value` of `max` fills the
// bar, `progressText` is the readout, and `message` must be empty for the bar
// to show. `value` and `max` stay plain digits because the OSD parses them
// with parseInt; only `progressText` goes through `formatNumber`, so the
// readout follows the language while the bar still fills. A duration of ""
// keeps the OSD's own default.
function osdPayload(backlight, formatNumber) {
  var format = formatNumber || String
  var highest = backlight && typeof backlight.levels === "number"
    ? Math.max(0, Math.floor(backlight.levels) - 1) : 0
  var level = osdLevel(backlight)
  return {
    icon: "keyboard",
    message: "",
    value: String(level),
    max: String(highest),
    progressText: format(level) + " / " + format(highest),
    duration: ""
  }
}

// The names `openlogi-bridge backlights --device <name>` may read, taken from
// the last snapshot so the OSD read skips the inventory and Solaar checks:
// online Devices that announce the backlight Capability. A name another
// online Device's name also matches is left out, the same rule
// `ambiguous_name` applies in the bridge; with no such name the caller does
// the full read instead.
function osdDeviceNames(snap) {
  var names = []
  if (!snap || typeof snap.devices.length !== "number") return names
  for (var i = 0; i < snap.devices.length; i++) {
    var device = snap.devices[i]
    if (!device || device.online !== true) continue
    if (!device.capabilities || device.capabilities.backlight !== true) continue
    var name = String(device.name || "").trim()
    if (name === "") continue
    var ambiguous = false
    for (var j = 0; j < snap.devices.length && !ambiguous; j++) {
      if (i === j) continue
      var other = snap.devices[j]
      if (!other || other.online !== true) continue
      if (String(other.name || "").trim().toLowerCase().indexOf(name.toLowerCase()) >= 0) ambiguous = true
    }
    if (!ambiguous) names.push(device.name)
  }
  return names
}

// What the last read saw, keyed by Device name because ids change on
// reconnect (docs/adr/0001). Used to tell which Device the user just changed.
function osdMemory(devices) {
  var memory = {}
  var eligible = osdDevices(devices)
  for (var i = 0; i < eligible.length; i++) {
    memory[String(eligible[i].name)] = { on: eligible[i].backlight.on === true, level: eligible[i].backlight.level }
  }
  return memory
}

// The Device to show and whether to show it. With several Devices, the first
// one whose level changed since `previous` wins; when none changed the first
// Device is still the answer. `forceShow` is the first read of a window
// opening: it shows even when the level matches the last read, but still
// prefers the Device that changed. `previous` null means there is no earlier
// read, so the first Device is the only answer.
function osdDevice(previous, devices, forceShow) {
  var eligible = osdDevices(devices)
  if (eligible.length === 0) return { device: null, changed: false }
  var chosen = eligible[0]
  var changed = previous === null || previous === undefined || forceShow === true
  if (previous !== null && previous !== undefined) {
    for (var i = 0; i < eligible.length; i++) {
      var device = eligible[i]
      var before = previous[String(device.name)]
      if (!before || before.on !== (device.backlight.on === true) || before.level !== device.backlight.level) {
        chosen = device
        changed = true
        break
      }
    }
  }
  return { device: chosen, changed: changed }
}

// How long the Listener's reports are kept: the card opens a few hundred
// milliseconds after a press, and the read that learns the pair needs the
// notification that came just before it.
var REPORT_WINDOW = 1500
// A learning read's answer can land just before the shell stamps the read's
// end, so the match allows this much slack around the read.
var ANSWER_MARGIN = 500

// One line from `openlogi-bridge watch`, or null for anything else. Fields
// are typed here too, so a malformed line cannot reach the OSD rules.
function parseReport(text) {
  var raw = null
  try { raw = JSON.parse(String(text || "")) } catch (error) { raw = null }
  if (!raw || typeof raw !== "object") return null
  if (typeof raw.source !== "string" || raw.source === "") return null
  if (typeof raw.feature !== "number" || typeof raw.function !== "number") return null
  if (!Array.isArray(raw.payload) || raw.payload.length < 2) return null
  var payload = []
  for (var i = 0; i < raw.payload.length; i++) {
    var byte = raw.payload[i]
    if (typeof byte !== "number" || !isFinite(byte) || byte < 0 || byte > 255) return null
    payload.push(Math.floor(byte))
  }
  return {
    source: raw.source, feature: Math.floor(raw.feature),
    function: Math.floor(raw.function), answer: raw.answer === true, payload: payload
  }
}

// A learned backlight, or a notification, is identified by the source and the
// feature index: only that keyboard's own backlight feature may move the OSD.
function pairKey(note) {
  if (!note) return ""
  return String(note.source) + "|" + String(note.feature)
}

// The Listener's reports still inside the window, oldest first. `notes`
// carries an `at` (milliseconds) stamped when the line arrived.
function keepReports(notes, now, windowMs) {
  var window = typeof windowMs === "number" ? windowMs : REPORT_WINDOW
  var cutoff = now - window
  var kept = []
  var list = notes || []
  for (var i = 0; i < list.length; i++) {
    if (typeof list[i].at !== "number" || list[i].at > cutoff) kept.push(list[i])
  }
  return kept
}

// Appends one report and drops the ones older than the window.
function addReport(notes, note, now, windowMs) {
  var stamped = {}
  for (var key in note) stamped[key] = note[key]
  if (typeof stamped.at !== "number") stamped.at = now
  return keepReports((notes || []).concat([stamped]), now, windowMs)
}

// The learned backlight pair, or null. Today's read gives `levels` and
// `level`; the newest kept notification with function 0 and the same two
// numbers in its first payload bytes names the feature that sent it. Nothing
// hard-codes the feature index: it is per device and cannot be asked for
// without sending a request (issue #4, docs/adr/0002).
function learnBacklight(notes, backlight) {
  if (!backlight || typeof backlight.levels !== "number" || typeof backlight.level !== "number") return null
  var levels = Math.floor(backlight.levels)
  var level = Math.floor(backlight.level)
  if (levels <= 0 || level < 0 || level >= levels) return null
  var list = notes || []
  for (var i = list.length - 1; i >= 0; i--) {
    var note = list[i]
    if (!note || note.answer === true || note.function !== 0) continue
    if (!Array.isArray(note.payload) || note.payload.length < 2) continue
    if (note.payload[0] !== levels || note.payload[1] !== level) continue
    return {
      source: String(note.source), feature: Math.floor(note.feature), levels: levels,
      at: typeof note.at === "number" ? note.at : 0, confirmed: true
    }
  }
  return null
}

// The learned backlight pair from the answer to OpenLogi's own read, or null.
// The answer is a long report with function 2 and a non-zero software id; its
// first two payload bytes carry the same levels and level the read returned.
// Only an answer that arrived inside the read (plus ANSWER_MARGIN) counts, so
// a stale answer from an earlier request cannot teach the wrong pair. The
// pair stays provisional until a notification confirms it.
function learnBacklightFromAnswer(notes, backlight, startedAt, endedAt, margin) {
  if (!backlight || typeof backlight.levels !== "number" || typeof backlight.level !== "number") return null
  if (typeof startedAt !== "number" || typeof endedAt !== "number") return null
  var levels = Math.floor(backlight.levels)
  var level = Math.floor(backlight.level)
  if (levels <= 0 || level < 0 || level >= levels) return null
  var slack = typeof margin === "number" ? margin : ANSWER_MARGIN
  var start = Math.min(startedAt, endedAt) - slack
  var end = Math.max(startedAt, endedAt) + slack
  var list = notes || []
  for (var i = list.length - 1; i >= 0; i--) {
    var note = list[i]
    if (!note || note.answer !== true || note.function !== 2) continue
    if (typeof note.at !== "number" || note.at < start || note.at > end) continue
    if (!Array.isArray(note.payload) || note.payload.length < 2) continue
    if (note.payload[0] !== levels || note.payload[1] !== level) continue
    return {
      source: String(note.source), feature: Math.floor(note.feature), levels: levels,
      at: note.at, confirmed: false, fromAnswer: true
    }
  }
  return null
}

// Confirm a pair learned from an answer with the first notification from it,
// or drop the pair when that notification carries another number of levels.
// A pair learned from a notification (the card-opening fallback) is already
// confirmed and is returned unchanged. `notification` is the note that
// confirmed it, so the caller can show the OSD it belongs to.
function confirmBacklight(learned, notes) {
  if (!learned) return { learned: null, notification: null }
  if (learned.confirmed === true) return { learned: learned, notification: null }
  var list = notes || []
  for (var i = 0; i < list.length; i++) {
    var note = list[i]
    if (!note || note.answer === true || note.function !== 0) continue
    if (pairKey(note) !== pairKey(learned)) continue
    if (typeof note.at === "number" && typeof learned.at === "number" && note.at <= learned.at) continue
    if (!Array.isArray(note.payload) || note.payload.length < 2) return { learned: null, notification: null }
    if (note.payload[0] !== learned.levels) return { learned: null, notification: null }
    return { learned: Object.assign({}, learned, { confirmed: true }), notification: note }
  }
  return { learned: learned, notification: null }
}

// The state a learned notification shows in the OSD, or null. Only a later
// notification from the learned pair and with the learned number of levels
// counts; its level is clamped to the steps the bar has.
function notificationBacklight(learned, note) {
  if (!learned || !note || note.answer === true || note.function !== 0) return null
  if (pairKey(learned) !== pairKey(note)) return null
  if (!Array.isArray(note.payload) || note.payload.length < 2) return null
  if (note.payload[0] !== learned.levels) return null
  if (typeof learned.at === "number" && typeof note.at === "number" && note.at <= learned.at) return null
  var levels = Math.floor(learned.levels)
  if (levels <= 0) return null
  var level = Math.max(0, Math.min(levels - 1, Math.floor(note.payload[1])))
  return { on: level > 0, level: level, levels: levels }
}

// Whether a learned pair has sent a matching notification inside the window:
// the card opening then skips its slower read and poll, because the OSD for
// that press is already up.
function hasRecentNotification(notes, learned, now, windowMs) {
  if (!learned) return false
  var window = typeof windowMs === "number" ? windowMs : REPORT_WINDOW
  var cutoff = now - window
  var list = notes || []
  for (var i = list.length - 1; i >= 0; i--) {
    var note = list[i]
    if (!note || note.answer === true || note.function !== 0) continue
    if (pairKey(note) !== pairKey(learned)) continue
    // The newest note from the pair is the one that matters: if it is not a
    // backlight level any more, the card-opening read is the right fallback.
    if (!Array.isArray(note.payload) || note.payload.length < 2) return false
    if (note.payload[0] !== learned.levels) return false
    return typeof note.at !== "number" || note.at >= cutoff
  }
  return false
}

// The bridge's answer to a change: "" when it landed, otherwise the text to
// show under the block. Bridge codes become sentences; OpenLogi's own
// messages are shown as they come.
function changeError(text, t) {
  var raw = null
  try { raw = JSON.parse(String(text || "")) } catch (error) { raw = null }
  if (!raw || typeof raw !== "object") return t("change.failed")
  if (raw.ok === true) return ""
  var code = String(raw.error || "")
  var known = ["device-gone", "invalid-change", "ambiguous-name", "missing", "agent", "solaar", "incompatible"]
  if (known.indexOf(code) >= 0) return t("change." + code)
  return code !== "" ? code : t("change.failed")
}

function channelLabel(channel, t) {
  if (!channel.paired) return fill(t("channel.empty"), [channel.channel])
  if (channel.name) return fill(t("channel.named"), [channel.channel, channel.name])
  return fill(t("channel.paired"), [channel.channel])
}

// A Capability detail OpenLogi could not read, shown at the top of its
// Section. Bridge codes become their sentence; anything else is OpenLogi's
// own message.
function detailError(code, t) {
  if (code === "ambiguous-name") return t("change.ambiguous-name")
  return fill(t("detail.error"), [code])
}

// The `hyprctl eval` Lua that adds (`closing` false) or removes (`closing`
// true) this plugin instance from the set of instances that need OpenLogi's
// Backlight Card hidden. The rule is enabled while any instance is loaded, so
// one bar instance going away with its screen does not unhide the card; it is
// disabled when the set is empty, which is the plugin unloading. `owner`
// identifies the instance and `session` the shell that created it: a newer
// session drops owners left by a crashed shell, and an older, delayed eval is
// ignored, so it cannot revive the rule. Disabling it is how Hyprland removes
// a named runtime rule; rules the user wrote have other names and are left
// alone. Borrowed from the shell's own remote-session service.
function backlightRuleLua(session, owner, closing) {
  var id = JSON.stringify(String(owner || ""))
  var token = Math.floor(Number(session))
  if (!(token >= 0)) token = 0
  var lua = "omarchy_logitech_panel_session = omarchy_logitech_panel_session or 0; "
    + "omarchy_logitech_panel_closed = omarchy_logitech_panel_closed or {}; "
    + "omarchy_logitech_panel_owners = omarchy_logitech_panel_owners or {}; "
    + "local session = " + token + "; "
    + "if session > omarchy_logitech_panel_session then "
    + "omarchy_logitech_panel_session = session; "
    + "omarchy_logitech_panel_closed = {}; "
    + "omarchy_logitech_panel_owners = {} end; "
    + "if session == omarchy_logitech_panel_session then "
  if (closing) {
    lua += "omarchy_logitech_panel_closed[" + id + "] = true; "
      + "omarchy_logitech_panel_owners[" + id + "] = nil; "
  } else {
    lua += "if not omarchy_logitech_panel_closed[" + id + "] then "
      + "omarchy_logitech_panel_owners[" + id + "] = true; "
  }
  lua += 'hl.window_rule({ name = "' + BACKLIGHT_RULE_NAME
    + '", match = { class = "^' + BACKLIGHT_CLASS + '$" }, float = true, '
    + 'workspace = "special silent", no_initial_focus = true, no_focus = true, enabled = '
  lua += closing ? "next(omarchy_logitech_panel_owners) ~= nil" : "true"
  lua += " }); "
  if (!closing) lua += "end "
  lua += "end"
  return lua
}
