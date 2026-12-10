import QtQuick
import QtTest
import "../Model.js" as Model

// The named Hyprland rule that hides OpenLogi's Backlight Card: installed when
// the plugin loads, disabled when it unloads, and never a rule the user wrote.
TestCase {
  id: testCase
  name: "BacklightRule"
  width: 200
  height: 200

  function makeRule(seen) {
    var component = Qt.createComponent(Qt.resolvedUrl("../BacklightRule.qml"))
    if (component.status !== Component.Ready) {
      fail("BacklightRule.qml did not load: " + component.errorString())
      return null
    }
    var rule = component.createObject(testCase, {
      run: function(lua) { seen.push(lua) }
    })
    verify(rule !== null)
    return rule
  }

  function destroyAndWait(rule, seen) {
    rule.destroy()
    for (var i = 0; i < 100 && seen.length < 2; i++) wait(10)
  }

  function test_the_rule_is_installed_when_the_plugin_loads() {
    var seen = []
    var rule = makeRule(seen)
    compare(seen.length, 1)
    var lua = seen[0]
    verify(lua.indexOf('name = "' + Model.BACKLIGHT_RULE_NAME + '"') >= 0)
    verify(lua.indexOf('class = "^' + Model.BACKLIGHT_CLASS + '$"') >= 0)
    verify(lua.indexOf('omarchy_logitech_panel_owners["') >= 0)
    verify(lua.indexOf('"] = true') >= 0)
    verify(lua.indexOf("local session = " + Model.SHELL_SESSION) >= 0)
    verify(lua.indexOf("enabled = true") >= 0)
    verify(lua.indexOf("float = true") >= 0)
    verify(lua.indexOf('workspace = "special silent"') >= 0)
    destroyAndWait(rule, seen)
    compare(seen.length, 2)
  }

  function test_the_rule_is_disabled_when_the_plugin_unloads() {
    var seen = []
    var rule = makeRule(seen)
    destroyAndWait(rule, seen)
    compare(seen.length, 2)
    verify(seen[1].indexOf('omarchy_logitech_panel_owners["') >= 0)
    verify(seen[1].indexOf('"] = nil') >= 0)
    verify(seen[1].indexOf("enabled = next(omarchy_logitech_panel_owners) ~= nil") >= 0)
    verify(seen[1].indexOf("enabled = false") < 0)
    verify(seen[1].indexOf('name = "' + Model.BACKLIGHT_RULE_NAME + '"') >= 0)
  }

  // Cleanup names only the rule this plugin created: it cannot match, disable
  // or reload a rule the user wrote by hand, and it never reloads the config.
  function test_cleanup_leaves_a_hand_made_rule_alone() {
    var lua = Model.backlightRuleLua(Model.SHELL_SESSION, "owner-1", true)
    compare(lua.match(/name = "[^"]*"/g), ['name = "' + Model.BACKLIGHT_RULE_NAME + '"'])
    verify(lua.indexOf("reload") < 0)
    verify(lua.indexOf("unset") < 0)
    verify(lua.indexOf("class = \"^" + Model.BACKLIGHT_CLASS + "$\"") >= 0)
  }

  // An install still in flight when the plugin unloads must not put the rule
  // back. The owner that closed itself is recorded in Hyprland's Lua state,
  // and cleanup counts the owners still loaded instead of disabling blindly.
  function test_a_late_install_cannot_revive_the_rule_after_unload() {
    var install = Model.backlightRuleLua(Model.SHELL_SESSION, "old-owner", false)
    var remove = Model.backlightRuleLua(Model.SHELL_SESSION, "old-owner", true)
    verify(install.indexOf('not omarchy_logitech_panel_closed["old-owner"]') >= 0)
    verify(remove.indexOf('omarchy_logitech_panel_closed["old-owner"] = true') >= 0)
    verify(remove.indexOf('omarchy_logitech_panel_owners["old-owner"] = nil') >= 0)
    // A newer owner is unaffected: cleanup counts the owners still loaded.
    verify(remove.indexOf("enabled = next(omarchy_logitech_panel_owners) ~= nil") >= 0)
  }

  // The bar runs one instance per screen. Unloading one screen must not
  // disable the rule while another instance is still loaded; only an empty
  // owner set does.
  function test_one_screen_going_away_keeps_the_rule_for_the_others() {
    var install = Model.backlightRuleLua(Model.SHELL_SESSION, "screen-1", false)
    var remove = Model.backlightRuleLua(Model.SHELL_SESSION, "screen-1", true)
    verify(install.indexOf('omarchy_logitech_panel_owners["screen-1"] = true') >= 0)
    verify(remove.indexOf('omarchy_logitech_panel_owners["screen-1"] = nil') >= 0)
    verify(remove.indexOf("enabled = next(omarchy_logitech_panel_owners) ~= nil") >= 0)
  }

  // A crashed shell leaves owners behind in Hyprland's Lua state. The next
  // shell has a larger session token and starts from an empty owner set; a
  // delayed eval from the old shell is ignored.
  function test_a_new_shell_session_drops_the_owners_a_crash_left() {
    var lua = Model.backlightRuleLua(Model.SHELL_SESSION, "screen-1", true)
    verify(lua.indexOf("local session = " + Model.SHELL_SESSION) >= 0)
    verify(lua.indexOf("if session > omarchy_logitech_panel_session then") >= 0)
    verify(lua.indexOf("omarchy_logitech_panel_owners = {} end") >= 0)
    verify(lua.indexOf("if session == omarchy_logitech_panel_session then") >= 0)
    var stale = Model.backlightRuleLua(Model.SHELL_SESSION - 1, "screen-1", false)
    verify(stale.indexOf("local session = " + (Model.SHELL_SESSION - 1)) >= 0)
  }
}
