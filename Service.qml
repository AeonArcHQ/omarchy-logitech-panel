import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import "Model.js" as Model

// Device state for one bar entry. `openlogi-bridge snapshot` is read on a
// timer: rarely while the panel is closed (battery changes slowly), often and
// with --details while it is open, so changes made on the keyboard itself
// (Fn+Esc, the backlight keys) show up. Changes go out one at a time through
// `openlogi-bridge set`, shown at once and confirmed by the next snapshot.
// `openlogi-bridge watch` listens read-only to the keyboard's HID++ reports.
// At start, one backlight read through OpenLogi teaches the pair from the
// keyboard's answer, so the first press already shows the OSD. If that answer
// does not arrive, the card-opening read teaches it instead. Changes still go
// through OpenLogi; nothing is ever written to a hidraw node.
Item {
  id: root

  // The panel is open: read the Capability details and read more often.
  property bool detailed: false
  property bool lowBatteryWarnings: true
  // The shell (bar.shell), so the OSD can be shown in-process. Null in a
  // context without one; the process fallback then shows it.
  property var shell: null
  // Translator for notification text; set by the panel.
  property var t: function(key) { return key }
  property var formatNumber: String

  property var snap: null
  // Device id -> { setting, message } for the last change that failed.
  property var changeErrors: ({})
  property bool busy: false

  readonly property string bridgePath: String(Qt.resolvedUrl("openlogi-bridge")).replace(/^file:\/\//, "")
  readonly property string phase: Model.phase(root.snap)
  // OpenLogi's backlight card is an ordinary tiled window. A runtime rule,
  // applied through `hyprctl eval`, sends it to a hidden special workspace
  // without focus, so it neither shows nor moves the layout. The plugin writes
  // no config file: a config reload drops runtime rules, so configreloaded
  // applies this one again.
  readonly property string backlightClass: "openlogi-backlight-osd"
  readonly property string hiddenBacklightRule: "hl.window_rule({ match = { class = \"^openlogi-backlight-osd$\" }, float = true, workspace = \"special silent\", no_initial_focus = true, no_focus = true })"

  property var _queue: []
  property var _running: null
  property var _warned: ({})
  property var _notices: []
  // Bump on every change sent; a snapshot records it when it starts and its
  // answer is dropped when a change went out in the meantime (it was read
  // before the change could land).
  property int _generation: 0
  property int _snapshotGeneration: 0
  // Recorded when a read starts, like _snapshotGeneration: whether this read
  // asks for the Capability details, so onSnapshot knows what it can keep.
  property bool _snapshotDetailed: false
  // Reads keep asking for the Capability details until one snapshot with
  // Devices lands; a Blocker or a still-searching answer keeps them coming.
  property bool _hasDetails: false
  // The backlight card's window is open: read the levels until it closes.
  property bool _osdOpen: false
  // The address the openwindow event gave, so an unrelated closewindow does
  // not stop the reads while OpenLogi's card is still open.
  property string _osdAddress: ""
  // What the last read saw, keyed by Device name; kept across openings so the
  // first read can pick the Device that changed.
  property var _osdSeen: null
  // The first read of this opening shows even when the level did not change;
  // the memory is kept across openings so a press on another Device still
  // shows that Device.
  property bool _osdForceShow: false
  // A level read was asked for while one was running: read again after it.
  property bool _osdAgain: false
  // Whether the 300 ms level poll runs while the card is open. A learned
  // notification that already showed the OSD stops it.
  property bool _osdPoll: false
  // The Listener's last reports, oldest first, and the learned backlight
  // pair. Both live only in memory.
  property var _reports: []
  property var _learned: null
  // The start-up learning read: when it started, and the online backlight
  // names it last tried, so a Device coming online triggers one more read.
  // Dates are milliseconds since the epoch and overflow a QML int, so this
  // stays a real (a double), as Date.now() returns.
  property real _learnStarted: 0
  property string _learnNames: ""
  // The newest payload that arrived while the fallback `omarchy-shell shell
  // summon` process was still running; shown when it exits, so a fast run of
  // key presses ends on the last level.
  property var _osdPending: null
  property bool _ruleAgain: false

  function refresh() {
    if (snapshotProcess.running) {
      root._again = true
      return
    }
    root._snapshotGeneration = root._generation
    root._snapshotDetailed = Model.readsDetails(root.detailed, root._hasDetails)
    snapshotProcess.command = root._snapshotDetailed ? [root.bridgePath, "snapshot", "--details"] : [root.bridgePath, "snapshot"]
    snapshotProcess.running = true
  }
  property bool _again: false

  onDetailedChanged: if (detailed) refresh()

  function change(deviceId, setting, value) {
    var device = Model.findDevice(root.snap, deviceId)
    if (device === null) return
    root.snap = Model.replaceDevice(root.snap, Model.withChange(device, setting, value))
    root._generation++
    // A newer change to the same setting replaces one still waiting.
    root._queue = root._queue.filter(function(job) { return job.id !== deviceId || job.setting !== setting })
      .concat([{ id: deviceId, setting: setting, value: value }])
    root.flush()
  }

  function flush() {
    if (changeProcess.running || root._queue.length === 0) return
    root._running = root._queue[0]
    root._queue = root._queue.slice(1)
    root.busy = true
    changeProcess.command = [root.bridgePath, "set", root._running.id, root._running.setting, root._running.value]
    changeProcess.running = true
  }

  function onSnapshot(text) {
    // A change sent since this snapshot started would be undone by it.
    if (root._snapshotGeneration !== root._generation) return
    if (changeProcess.running || root._queue.length > 0) return
    var result = Model.applySnapshot(root.snap, text, root._snapshotDetailed)
    // Once a snapshot with Devices lands the reads stop asking for details;
    // a Blocker or still-searching answer must not take that back.
    root._hasDetails = root._hasDetails || result.hasDetails
    root.snap = result.snap
    root.maybeLearnBacklight()
    var due = Model.warnings(root._warned, result.snap.devices)
    root._warned = due.memory
    if (root.lowBatteryWarnings) {
      for (var i = 0; i < due.notify.length; i++) root.warn(due.notify[i])
    }
  }

  function applyHiddenBacklightRule() {
    if (ruleProcess.running) {
      root._ruleAgain = true
      return
    }
    ruleProcess.command = ["hyprctl", "eval", root.hiddenBacklightRule]
    ruleProcess.running = true
  }

  // One backlight read before the first press. The Listener hears the answer
  // to OpenLogi's request and learns the pair without showing an OSD. Runs
  // when the Listener is up and nothing is learned, at start and when the set
  // of online backlight Devices changes (a Device came online).
  function maybeLearnBacklight() {
    if (root._learned !== null) return
    if (!listenerProcess.running || learnProcess.running) return
    var names = Model.osdDeviceNames(root.snap)
    if (names.length === 0) {
      root._learnNames = ""
      return
    }
    var key = names.join("|")
    if (key === root._learnNames) return
    root._learnNames = key
    root._learnStarted = Date.now()
    var command = [root.bridgePath, "backlights"]
    for (var i = 0; i < names.length; i++) {
      command.push("--device")
      command.push(names[i])
    }
    learnProcess.command = command
    learnProcess.running = true
  }

  function onLearning(text) {
    var ended = Date.now()
    var parsed = Model.parseBacklights(text)
    if (parsed === null) return
    root._reports = Model.keepReports(root._reports, ended)
    var learned = null
    for (var i = 0; i < parsed.devices.length && learned === null; i++) {
      learned = Model.learnBacklightFromAnswer(root._reports, parsed.devices[i].backlight,
        root._learnStarted, ended, Model.ANSWER_MARGIN)
    }
    if (learned === null) return
    root._learned = learned
    // A notification that arrived before the read finished can already
    // confirm the provisional pair; show the level it carried.
    var confirmation = Model.confirmBacklight(root._learned, root._reports)
    root._learned = confirmation.learned
    if (confirmation.notification === null) return
    var backlight = Model.notificationBacklight(root._learned, confirmation.notification)
    if (backlight !== null) root.showOsd(backlight)
  }

  function readBacklights() {
    if (backlightsProcess.running) {
      root._osdAgain = true
      return
    }
    // The last snapshot already names the Devices worth reading, so this skips
    // the bridge's inventory and Solaar checks and reads only those names. A
    // first opening, or a snapshot with no such Device yet, keeps the full
    // read.
    var names = Model.osdDeviceNames(root.snap)
    var command = [root.bridgePath, "backlights"]
    for (var i = 0; i < names.length; i++) {
      command.push("--device")
      command.push(names[i])
    }
    backlightsProcess.command = command
    backlightsProcess.running = true
  }

  function onBacklights(text) {
    // A read that lands after the card closed must not flash the OSD.
    if (!root._osdOpen) return
    var parsed = Model.parseBacklights(text)
    if (parsed === null) return
    var decision = Model.osdDevice(root._osdSeen, parsed.devices, root._osdForceShow)
    if (decision.device === null) return
    root._osdSeen = Model.osdMemory(parsed.devices)
    root._osdForceShow = false
    // Today's read teaches which feature on which source sent the backlight
    // notification. A read that does not match keeps what was learned before.
    root._reports = Model.keepReports(root._reports, Date.now())
    root._learned = Model.learnBacklight(root._reports, decision.device.backlight) || root._learned
    if (decision.changed) root.showOsd(decision.device.backlight)
  }

  // One line from the Listener: a notification or an answer. The first
  // notification from a pair learned from an answer confirms it, or drops it
  // when its levels no longer match so the card-opening read can take over.
  function onListenerLine(line) {
    var note = Model.parseReport(line)
    if (note === null) return
    root._reports = Model.addReport(root._reports, note, Date.now())
    if (root._learned !== null && note.answer !== true) {
      var confirmation = Model.confirmBacklight(root._learned, root._reports)
      root._learned = confirmation.learned
    }
    var backlight = Model.notificationBacklight(root._learned, note)
    if (backlight === null) return
    // The OSD for this press is already up: the poll would only show it again.
    root._osdPoll = false
    root.showOsd(backlight)
  }

  // Omarchy's own keyboard-backlight indicator, so the OSD matches the one
  // the brightness keys show. The shell shows it in-process, as its Background
  // plugin opens the image picker; only when there is no shell or it refuses
  // does the out-of-process form run, at most one at a time.
  function showOsd(backlight) {
    var json = JSON.stringify(Model.osdPayload(backlight, root.formatNumber))
    if (root.shell && typeof root.shell.summon === "function") {
      var shown = false
      try { shown = root.shell.summon("omarchy.osd", json) } catch (error) { shown = false }
      if (shown) {
        // The in-process OSD already carries the newest level; a payload still
        // waiting for the fallback process would only show an older one.
        root._osdPending = null
        return
      }
    }
    root.showOsdProcess(json)
  }

  function showOsdProcess(json) {
    if (osdProcess.running) {
      root._osdPending = json
      return
    }
    osdProcess.command = ["omarchy-shell", "shell", "summon", "omarchy.osd", json]
    osdProcess.running = true
  }

  function showPendingOsd() {
    if (root._osdPending === null) return
    var json = root._osdPending
    root._osdPending = null
    root.showOsdProcess(json)
  }

  function onHyprlandEvent(event) {
    if (!event || !event.name) return
    var name = String(event.name)
    if (name === "configreloaded") {
      // Runtime rules do not survive a reload.
      root.applyHiddenBacklightRule()
      return
    }
    if (name === "openwindow") {
      var fields = String(event.data || "").split(",")
      if (fields.length < 3 || fields[2] !== root.backlightClass) return
      root._osdOpen = true
      root._osdAddress = fields[0]
      root._osdForceShow = true
      // A learned pair that just sent a notification already showed the OSD
      // for this press; reading now would only show a second, slower one.
      if (root._learned !== null
          && Model.hasRecentNotification(root._reports, root._learned, Date.now())) {
        root._osdPoll = false
        return
      }
      root._osdPoll = true
      root.readBacklights()
      osdTimer.restart()
    } else if (name === "closewindow" && root._osdOpen) {
      var closed = String(event.data || "").split(",")[0]
      if (closed !== root._osdAddress) return
      root._osdOpen = false
      root._osdAddress = ""
      root._osdPoll = false
      osdTimer.stop()
    }
  }

  Component.onCompleted: {
    root.applyHiddenBacklightRule()
    root.maybeLearnBacklight()
  }

  Connections {
    target: Hyprland
    function onRawEvent(event) { root.onHyprlandEvent(event) }
  }

  Timer {
    id: osdTimer
    interval: 300
    repeat: true
    running: root._osdPoll
    onTriggered: root.readBacklights()
  }

  function warn(notice) {
    var title = root.t("warning.title")
    var body = Model.fill(root.t(notice.threshold === Model.CRITICAL ? "warning.critical" : "warning.low"),
      [notice.name, root.formatNumber(notice.percentage)])
    root._notices = root._notices.concat([[
      "notify-send", "--app-name=Logitech Panel", "--icon=input-keyboard",
      "--urgency=" + (notice.threshold === Model.CRITICAL ? "critical" : "normal"),
      title, Model.escapeMarkup(body)
    ]])
    root.flushNotices()
  }

  function flushNotices() {
    if (notifyProcess.running || root._notices.length === 0) return
    notifyProcess.command = root._notices[0]
    root._notices = root._notices.slice(1)
    notifyProcess.running = true
  }

  Timer {
    id: pollTimer
    running: true
    repeat: true
    triggeredOnStart: true
    // While OpenLogi is still looking for Devices, look again soon.
    interval: root.detailed ? 4000 : (root.phase === "searching" || root.phase === "starting" ? 3000 : 60000)
    onTriggered: root.refresh()
  }

  Process {
    id: snapshotProcess
    running: false
    command: []
    stdout: StdioCollector { id: snapshotOut; waitForEnd: true }
    onExited: function(exitCode) {
      root.onSnapshot(snapshotOut.text)
      if (root._again) {
        root._again = false
        root.refresh()
      }
    }
  }

  Process {
    id: changeProcess
    running: false
    command: []
    stdout: StdioCollector { id: changeOut; waitForEnd: true }
    onExited: function(exitCode) {
      var job = root._running
      var message = Model.changeError(changeOut.text, root.t)
      var errors = Object.assign({}, root.changeErrors)
      if (message === "") delete errors[job.id]
      else errors[job.id] = { setting: job.setting, message: message }
      root.changeErrors = errors
      root._running = null
      root.busy = false
      root.flush()
      if (!changeProcess.running) root.refresh()
    }
  }

  Process {
    id: notifyProcess
    running: false
    command: []
    onExited: root.flushNotices()
  }

  Process {
    id: ruleProcess
    running: false
    command: []
    onExited: function(exitCode) {
      if (root._ruleAgain) {
        root._ruleAgain = false
        root.applyHiddenBacklightRule()
      }
    }
  }

  Process {
    id: backlightsProcess
    running: false
    command: []
    stdout: StdioCollector { id: backlightsOut; waitForEnd: true }
    onExited: function(exitCode) {
      root.onBacklights(backlightsOut.text)
      if (root._osdAgain) {
        root._osdAgain = false
        root.readBacklights()
      }
    }
  }

  // One backlight read through OpenLogi at start, to learn the pair from the
  // keyboard's answer before the first press. It never shows the OSD.
  Process {
    id: learnProcess
    running: false
    command: []
    stdout: StdioCollector { id: learnOut; waitForEnd: true }
    onExited: function(exitCode) {
      root.onLearning(learnOut.text)
      // The online set may have changed while this read ran.
      root.maybeLearnBacklight()
    }
  }

  // The Listener is long-lived and read-only; Service restarts it after a
  // short pause when it exits. With no hidraw node it exits quietly, and the
  // card-opening read below keeps the OSD working as in #3.
  Process {
    id: listenerProcess
    command: [root.bridgePath, "watch"]
    running: true
    stdout: SplitParser { onRead: function(line) { root.onListenerLine(line) } }
    onRunningChanged: {
      if (running) root.maybeLearnBacklight()
    }
    onExited: function(exitCode) { listenerRestart.restart() }
  }

  Timer {
    id: listenerRestart
    interval: 2000
    onTriggered: listenerProcess.running = true
  }

  Process {
    id: osdProcess
    running: false
    command: []
    onExited: function(exitCode) { root.showPendingOsd() }
  }
}
