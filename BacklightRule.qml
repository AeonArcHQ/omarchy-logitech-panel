import QtQuick
import "Model.js" as Model

// Keeps OpenLogi's Backlight Card hidden while the plugin runs, with a named
// Hyprland rule. The bar runs one instance per screen, so each one adds its
// owner and removes it on unload; the rule is disabled only when the last
// instance is gone, which is the plugin unloading. `run` executes one Lua
// snippet (Service runs it through `hyprctl eval`; tests capture it), so this
// file imports no Quickshell and can be tested offscreen.
Item {
  id: root

  visible: false

  // Runs one `hyprctl eval` Lua snippet. Injected by Service.
  property var run: function(lua) {}

  // Identifies this plugin instance in Hyprland's Lua state. The bar runs one
  // per screen, so an instance going away only removes its own owner; the
  // rule stays on until the last one unloads. An installation still in flight
  // after this instance is destroyed finds its owner in the closed set and
  // does nothing.
  readonly property string owner: Date.now().toString() + "-" + Math.random().toString(36).slice(2)

  function install() {
    root.run(Model.backlightRuleLua(Model.SHELL_SESSION, root.owner, false))
  }

  function remove() {
    root.run(Model.backlightRuleLua(Model.SHELL_SESSION, root.owner, true))
  }

  Component.onCompleted: root.install()
  Component.onDestruction: root.remove()
}
