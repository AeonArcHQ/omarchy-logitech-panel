import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
loader = importlib.machinery.SourceFileLoader("openlogi_bridge", str(ROOT / "openlogi-bridge"))
spec = importlib.util.spec_from_loader("openlogi_bridge", loader)
bridge = importlib.util.module_from_spec(spec)
loader.exec_module(bridge)

KEYBOARD_ID = "direct 046d:b369"

# Output of OpenLogi 0.9.0 against an MX Keys Mini over Bluetooth, 2026-11-12.
DEVICES = {
    "schema_version": 1, "ok": True,
    "data": {"inventory": "ready", "devices": [{
        "id": KEYBOARD_ID, "name": "MX Keys Mini", "kind": "keyboard", "online": True,
        "battery": {"percentage": 100, "level": "full", "status": "discharging"},
        "capabilities": {"fn_lock": True, "backlight": True, "easy_switch": True, "dpi": False},
    }]},
}
FN_LOCK = {"schema_version": 1, "ok": True,
           "data": {"device": KEYBOARD_ID, "persistence": "not_saved", "fn_lock": False, "default_fn_lock": False}}
EASY_SWITCH = {"schema_version": 1, "ok": True, "data": {
    "device": KEYBOARD_ID, "current_channel": 1, "can_rename": True, "channels": [
        {"channel": 1, "paired": True, "connection": "bluetooth", "name": "omarchy", "name_max_len": 24, "os": None},
        {"channel": 2, "paired": False, "connection": "unknown", "name": None, "name_max_len": 24, "os": None},
        {"channel": 3, "paired": False, "connection": "unknown", "name": None, "name_max_len": 24, "os": None},
    ]}}
BACKLIGHT_AUTO = (
    "device: MX Keys Mini (direct 046d:b369)\n"
    "  current: enabled=true mode=automatic (ambient-light sensor) status=on (following ambient light) "
    "level=2/7 battery-saving=true duration=15s\n"
    "  offers: on/off, auto, level, battery-saving, duration\n")
BACKLIGHT_SET = (
    "device: MX Keys Mini (direct 046d:b369)\n"
    "  current: enabled=true mode=automatic (ambient-light sensor) status=on (level from backlight keys) "
    "level=0/7 battery-saving=true duration=15s\n"
    "  read-back: enabled=false mode=permanent manual (software) status=off (disabled by software) "
    "level=0/7 battery-saving=true duration=15s\n"
    "✓ backlight off — persisted to the keyboard, survives reconnect and power cycle\n")
AGENT_DOWN = {"schema_version": 1, "ok": False, "error": {
    "code": "agent_unavailable", "message": "could not reach the agent's IPC endpoint: Connection refused (os error 111)"}}


class FakeOpenLogi:
    """Answers OpenLogi command lines from a table and records every call."""

    def __init__(self, answers):
        self.answers = answers
        self.calls = []

    def __call__(self, args):
        self.calls.append(args)
        key = " ".join(args)
        for prefix, answer in self.answers.items():
            if key.startswith(prefix):
                code, out, err = answer
                return code, json.dumps(out) if isinstance(out, dict) else out, err
        raise AssertionError("unexpected openlogi call: " + key)


def healthy(**extra):
    answers = {
        "api devices": (0, DEVICES, ""),
        "api fn-lock --device " + KEYBOARD_ID + " --set": (0, FN_LOCK, ""),
        "api fn-lock": (0, FN_LOCK, ""),
        "api easy-switch": (0, EASY_SWITCH, ""),
        "backlight --device MX Keys Mini status": (0, BACKLIGHT_AUTO, ""),
        "backlight --device MX Keys Mini": (0, BACKLIGHT_SET, ""),
    }
    answers.update(extra)
    return FakeOpenLogi(answers)


class ParseBacklightTest(unittest.TestCase):
    def test_automatic_mode_with_its_level_and_offers(self):
        self.assertEqual(bridge.parse_backlight(BACKLIGHT_AUTO), {
            "on": True, "auto": True, "level": 2, "levels": 8,
            "offers": ["on/off", "auto", "level", "battery-saving", "duration"]})

    def test_read_back_wins_over_the_state_before_the_change(self):
        parsed = bridge.parse_backlight(BACKLIGHT_SET)
        self.assertEqual((parsed["on"], parsed["auto"], parsed["level"]), (False, False, 0))

    def test_text_without_a_state_line_is_not_a_backlight(self):
        self.assertIsNone(bridge.parse_backlight("Error: something"))
        self.assertIsNone(bridge.parse_backlight(""))


class ErrorLineTest(unittest.TestCase):
    def test_first_error_line_without_its_prefix(self):
        text = "Error: no matching online backlight device; use --device <unique name substring>.\nOnline HID++ devices:\n"
        self.assertEqual(bridge.error_line(text), "no matching online backlight device; use --device <unique name substring>.")

    def test_the_reason_under_caused_by_wins_over_the_action(self):
        text = "Error: set backlight level 9\n\nCaused by:\n    the keyboard does not offer backlight level 9\n"
        self.assertEqual(bridge.error_line(text), "the keyboard does not offer backlight level 9")
        text = "Error: x\n\nCaused by:\n    0: could not reach the agent\n    1: Connection refused\n"
        self.assertEqual(bridge.error_line(text), "could not reach the agent")

    def test_long_or_empty_output_still_gives_a_bounded_message(self):
        self.assertLessEqual(len(bridge.error_line("Error: " + "x" * 2000)), bridge.MAX_TEXT)
        self.assertTrue(bridge.error_line(""))


class SnapshotTest(unittest.TestCase):
    def test_a_healthy_keyboard_without_details(self):
        fake = healthy()
        snap = bridge.snapshot(fake, details=False, solaar=False)
        self.assertIsNone(snap["blocker"])
        self.assertEqual(snap["inventory"], "ready")
        device = snap["devices"][0]
        self.assertEqual(device, {
            "id": KEYBOARD_ID, "name": "MX Keys Mini", "kind": "keyboard", "online": True,
            "battery": {"percentage": 100, "status": "discharging"},
            "capabilities": {"backlight": True, "fn_lock": True, "easy_switch": True}})
        self.assertEqual(fake.calls, [["api", "devices"]])

    def test_details_read_every_announced_capability(self):
        snap = bridge.snapshot(healthy(), details=True, solaar=False)
        device = snap["devices"][0]
        self.assertEqual(device["fn_lock"], False)
        self.assertEqual(device["backlight"]["level"], 2)
        self.assertEqual(device["easy_switch"], {"current": 1, "channels": [
            {"channel": 1, "paired": True, "name": "omarchy"},
            {"channel": 2, "paired": False, "name": ""},
            {"channel": 3, "paired": False, "name": ""}]})

    def test_details_skip_offline_devices_and_missing_capabilities(self):
        offline = json.loads(json.dumps(DEVICES))
        offline["data"]["devices"][0]["online"] = False
        fake = healthy(**{"api devices": (0, offline, "")})
        bridge.snapshot(fake, details=True, solaar=False)
        self.assertEqual(fake.calls, [["api", "devices"]])

    def test_a_failed_detail_is_kept_on_the_device_not_raised_as_a_blocker(self):
        refused = {"schema_version": 1, "ok": False, "error": {"code": "unsupported", "message": "not answering"}}
        snap = bridge.snapshot(healthy(**{"api fn-lock": (1, refused, "")}), details=True, solaar=False)
        self.assertIsNone(snap["blocker"])
        self.assertEqual(snap["devices"][0]["errors"], {"fn_lock": "not answering"})
        self.assertNotIn("fn_lock", snap["devices"][0])

    def test_agent_down_is_a_blocker(self):
        snap = bridge.snapshot(healthy(**{"api devices": (1, AGENT_DOWN, "")}), details=True, solaar=False)
        self.assertEqual(snap["blocker"], "agent")
        self.assertEqual(snap["devices"], [])

    def test_openlogi_missing_is_a_blocker(self):
        def missing(args):
            raise bridge.OpenLogiMissing()
        self.assertEqual(bridge.snapshot(missing, details=False, solaar=False)["blocker"], "missing")

    def test_solaar_running_is_a_blocker_even_when_openlogi_answers(self):
        self.assertEqual(bridge.snapshot(healthy(), details=False, solaar=True)["blocker"], "solaar")

    def test_an_unknown_schema_or_garbage_is_incompatible(self):
        newer = dict(DEVICES, schema_version=2)
        self.assertEqual(bridge.snapshot(healthy(**{"api devices": (0, newer, "")}), False, False)["blocker"], "incompatible")
        self.assertEqual(bridge.snapshot(healthy(**{"api devices": (0, "not json", "")}), False, False)["blocker"], "incompatible")
        refused = {"schema_version": 1, "ok": False, "error": {
            "code": "unsupported_schema", "message": "this bridge speaks schema 1"}}
        self.assertEqual(bridge.snapshot(healthy(**{"api devices": (1, refused, "")}), False, False)["blocker"], "incompatible")

    def test_a_timeout_is_the_agent_not_an_incompatible_openlogi(self):
        timed_out = healthy(**{"api devices": (124, "", "Error: openlogi did not answer within 10 seconds")})
        self.assertEqual(bridge.snapshot(timed_out, details=False, solaar=False)["blocker"], "agent")

    def test_an_unknown_envelope_error_is_the_agent_not_incompatible(self):
        refused = {"schema_version": 1, "ok": False, "error": {
            "code": "hidpp_busy", "message": "the device did not answer"}}
        self.assertEqual(bridge.snapshot(healthy(**{"api devices": (1, refused, "")}), False, False)["blocker"], "agent")

    def test_device_fields_are_bounded_and_typed(self):
        hostile = json.loads(json.dumps(DEVICES))
        entry = hostile["data"]["devices"][0]
        entry["name"] = "<img src=x>" + "A" * 500
        entry["kind"] = "toaster"
        entry["battery"] = {"percentage": 900, "status": "on fire"}
        hostile["data"]["devices"] = [entry] * 100
        snap = bridge.snapshot(healthy(**{"api devices": (0, hostile, "")}), False, False)
        self.assertLessEqual(len(snap["devices"]), bridge.MAX_DEVICES)
        device = snap["devices"][0]
        self.assertLessEqual(len(device["name"]), bridge.MAX_NAME)
        self.assertEqual(device["kind"], "other")
        self.assertEqual(device["battery"], {"percentage": None, "status": "unknown"})


class BacklightsTest(unittest.TestCase):
    def test_only_online_devices_with_the_capability_are_read(self):
        raw = json.loads(json.dumps(DEVICES))
        raw["data"]["devices"].append(dict(raw["data"]["devices"][0], id="bolt 046d:c548", name="MX Mechanical"))
        raw["data"]["devices"].append(dict(raw["data"]["devices"][0], id="sleeping", name="Sleeping", online=False))
        raw["data"]["devices"].append(dict(raw["data"]["devices"][0], id="mouse", name="Mouse",
                                          capabilities={"backlight": False, "fn_lock": False, "easy_switch": False}))
        fake = healthy(**{"api devices": (0, raw, ""),
                          "backlight --device MX Mechanical status": (0, BACKLIGHT_AUTO, "")})
        result = bridge.backlights(fake, solaar=False)
        self.assertIsNone(result["blocker"])
        self.assertEqual([d["name"] for d in result["devices"]], ["MX Keys Mini", "MX Mechanical"])
        self.assertEqual(result["devices"][0]["backlight"]["level"], 2)
        self.assertTrue(result["devices"][0]["online"])
        self.assertTrue(result["devices"][0]["capabilities"]["backlight"])
        self.assertEqual([call[2] for call in fake.calls if call[0] == "backlight"], ["MX Keys Mini", "MX Mechanical"])

    def test_a_blocker_lists_no_devices_and_reads_nothing(self):
        fake = healthy(**{"api devices": (1, AGENT_DOWN, "")})
        self.assertEqual(bridge.backlights(fake, solaar=False), {"blocker": "agent", "devices": []})
        self.assertEqual(fake.calls, [["api", "devices"]])

    def test_an_unreadable_backlight_is_left_out_instead_of_guessed(self):
        devices = json.loads(json.dumps(DEVICES))
        devices["data"]["devices"].append(dict(devices["data"]["devices"][0], id="bolt 046d:c548", name="MX Keys Mini"))
        fake = healthy(**{"api devices": (0, devices, "")})
        # Both names match each other, so read_backlight refuses both as ambiguous.
        self.assertEqual(bridge.backlights(fake, solaar=False)["devices"], [])

    def test_solaar_is_a_blocker_even_when_openlogi_answers(self):
        self.assertEqual(bridge.backlights(healthy(), solaar=True), {"blocker": "solaar", "devices": []})

    def test_the_main_command_dispatches_backlights(self):
        fake = healthy()
        out = io.StringIO()
        with mock.patch.object(bridge, "run_openlogi", fake), \
                mock.patch.object(bridge, "solaar_running", return_value=False), \
                contextlib.redirect_stdout(out):
            self.assertEqual(bridge.main(["backlights"]), 0)
        printed = json.loads(out.getvalue())
        self.assertEqual(printed["devices"][0]["name"], "MX Keys Mini")

    def test_named_devices_are_read_without_the_inventory_or_solaar_checks(self):
        fake = healthy()
        with mock.patch.object(bridge, "solaar_running", side_effect=AssertionError("Solaar checked")), \
                contextlib.redirect_stdout(io.StringIO()) as out, \
                mock.patch.object(bridge, "run_openlogi", fake):
            self.assertEqual(bridge.main(["backlights", "--device", "MX Keys Mini"]), 0)
        printed = json.loads(out.getvalue())
        self.assertIsNone(printed["blocker"])
        self.assertEqual([d["name"] for d in printed["devices"]], ["MX Keys Mini"])
        self.assertEqual(printed["devices"][0]["backlight"]["level"], 2)
        self.assertTrue(printed["devices"][0]["online"])
        self.assertTrue(printed["devices"][0]["capabilities"]["backlight"])
        # Only the status read ran: no `api devices`, no `pgrep solaar`.
        self.assertEqual(fake.calls, [["backlight", "--device", "MX Keys Mini", "status"]])

    def test_named_devices_keep_the_caller_order_and_skip_unreadable_or_repeated_names(self):
        fake = healthy(**{
            "backlight --device Gone status": (1, "", "Error: no matching online backlight device\n"),
            "backlight --device MX Mechanical status": (0, BACKLIGHT_AUTO, ""),
        })
        result = bridge.backlights(fake, solaar=False,
                                   names=["MX Keys Mini", "Gone", "MX Keys Mini", "MX Mechanical"])
        self.assertEqual([d["name"] for d in result["devices"]], ["MX Keys Mini", "MX Mechanical"])
        self.assertEqual([call[2] for call in fake.calls if call[0] == "backlight"],
                         ["MX Keys Mini", "Gone", "MX Mechanical"])

    def test_named_devices_report_missing_openlogi(self):
        def missing(args):
            raise bridge.OpenLogiMissing()
        self.assertEqual(bridge.backlights(missing, solaar=False, names=["MX Keys Mini"]),
                         {"blocker": "missing", "devices": []})

    def test_a_malformed_device_list_is_rejected_before_openlogi(self):
        fake = healthy()
        with mock.patch.object(bridge, "run_openlogi", fake), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(bridge.main(["backlights", "--device"]), 2)
            self.assertEqual(bridge.main(["backlights", "--nope", "MX Keys Mini"]), 2)
        self.assertEqual(fake.calls, [])


class ChangeTest(unittest.TestCase):
    def test_fn_lock_is_set_and_saved(self):
        fake = healthy()
        self.assertEqual(bridge.change(fake, KEYBOARD_ID, "fn-lock", "on"), {"ok": True})
        self.assertEqual(fake.calls[-1], ["api", "fn-lock", "--device", KEYBOARD_ID, "--set", "on", "--save"])

    def test_backlight_goes_by_the_device_name(self):
        fake = healthy()
        self.assertEqual(bridge.change(fake, KEYBOARD_ID, "backlight", "level:3"), {"ok": True})
        self.assertEqual(fake.calls[-1], ["backlight", "--device", "MX Keys Mini", "level", "3"])
        bridge.change(fake, KEYBOARD_ID, "backlight", "auto:off")
        self.assertEqual(fake.calls[-1], ["backlight", "--device", "MX Keys Mini", "auto", "off"])
        bridge.change(fake, KEYBOARD_ID, "backlight", "off")
        self.assertEqual(fake.calls[-1], ["backlight", "--device", "MX Keys Mini", "off"])

    def test_values_outside_the_vocabulary_never_reach_openlogi(self):
        for setting, value in [("fn-lock", "maybe"), ("backlight", "level:99"), ("backlight", "level:x"),
                               ("backlight", "rm -rf"), ("dpi", "800")]:
            fake = healthy()
            result = bridge.change(fake, KEYBOARD_ID, setting, value)
            self.assertFalse(result["ok"], (setting, value))
            self.assertEqual(fake.calls, [], (setting, value))

    def test_an_unknown_device_is_refused(self):
        result = bridge.change(healthy(), "direct 046d:0000", "fn-lock", "on")
        self.assertEqual(result, {"ok": False, "error": "device-gone"})

    def test_a_backlight_change_refuses_a_name_that_matches_another_device(self):
        devices = json.loads(json.dumps(DEVICES))
        devices["data"]["devices"].append(
            dict(devices["data"]["devices"][0], id="bolt 046d:c548", name="MX Keys"))
        fake = healthy(**{"api devices": (0, devices, "")})
        self.assertEqual(bridge.change(fake, "bolt 046d:c548", "backlight", "off"),
                         {"ok": False, "error": "ambiguous-name"})
        self.assertEqual(fake.calls, [["api", "devices"]])

    def test_the_detail_read_stores_an_error_instead_of_reading_the_wrong_device(self):
        devices = json.loads(json.dumps(DEVICES))
        devices["data"]["devices"].append(
            dict(devices["data"]["devices"][0], id="bolt 046d:c548", name="MX Keys"))
        fake = healthy(**{"api devices": (0, devices, ""),
                          "api fn-lock --device bolt 046d:c548": (0, FN_LOCK, ""),
                          "api easy-switch --device bolt 046d:c548": (0, EASY_SWITCH, "")})
        snap = bridge.snapshot(fake, details=True, solaar=False)
        mx_keys = next(d for d in snap["devices"] if d["id"] == "bolt 046d:c548")
        self.assertEqual(mx_keys["errors"]["backlight"], "ambiguous-name")
        self.assertNotIn("backlight", mx_keys)
        for call in fake.calls:
            self.assertNotEqual(call[:3], ["backlight", "--device", "MX Keys"])

    def test_a_refused_change_carries_openlogi_s_message(self):
        failing = healthy(**{"backlight --device MX Keys Mini": (1, "", "Error: the keyboard did not answer\n")})
        self.assertEqual(bridge.change(failing, KEYBOARD_ID, "backlight", "on"),
                         {"ok": False, "error": "the keyboard did not answer"})


# The unsolicited long report captured in issue #4 when the owner stepped the
# backlight: 11 ff 0b 00 08 LL 04 00 ... (level 5 here).
BACKLIGHT_NOTIFICATION = bytes.fromhex("11ff0b0008050400") + bytes(12)
# The answer OpenLogi's `backlight status` request draws from the keyboard:
# 11 ff 0b 21 08 LL 04 ... (function 2, software id 1, level 2 here).
BACKLIGHT_ANSWER = bytes.fromhex("11ff0b2108020400") + bytes(12)


class ReportTest(unittest.TestCase):
    def test_the_captured_backlight_notification_parses(self):
        self.assertEqual(bridge.parse_report(BACKLIGHT_NOTIFICATION), {
            "device": 0xFF, "feature": 0x0B, "function": 0, "answer": False,
            "payload": [8, 5, 4, 0] + [0] * 12})

    def test_a_short_report_prints_nothing(self):
        self.assertIsNone(bridge.parse_report(bytes.fromhex("10ff0b00") + bytes(3)))

    def test_a_keyboard_report_containing_0x11_prints_nothing(self):
        # A keyboard input report shares the node; its payload byte 0x11 must
        # not be mistaken for the start of a HID++ notification.
        self.assertIsNone(bridge.parse_report(bytes.fromhex("0100001100000000")))

    def test_an_answer_is_parsed_and_marked(self):
        self.assertEqual(bridge.parse_report(BACKLIGHT_ANSWER), {
            "device": 0xFF, "feature": 0x0B, "function": 2, "answer": True,
            "payload": [8, 2, 4, 0] + [0] * 12})

    def test_a_truncated_or_foreign_report_prints_nothing(self):
        self.assertIsNone(bridge.parse_report(BACKLIGHT_NOTIFICATION[:10]))
        self.assertIsNone(bridge.parse_report(bytes([0x12]) + BACKLIGHT_NOTIFICATION[1:]))
        self.assertIsNone(bridge.parse_report("not bytes"))

    def test_the_line_names_the_source_feature_function_and_payload(self):
        line = bridge.report_line({"identity": "e4:5f:01:00:00:00"}, BACKLIGHT_NOTIFICATION)
        self.assertEqual(line, {
            "source": "e4:5f:01:00:00:00:255", "feature": 11, "function": 0,
            "answer": False, "payload": [8, 5, 4, 0] + [0] * 12})
        self.assertIsNone(bridge.report_line({"identity": "x"}, bytes(20)))

    def test_an_answer_line_is_marked_as_an_answer(self):
        line = bridge.report_line({"identity": "e4:5f:01:00:00:00"}, BACKLIGHT_ANSWER)
        self.assertEqual(line, {
            "source": "e4:5f:01:00:00:00:255", "feature": 11, "function": 2,
            "answer": True, "payload": [8, 2, 4, 0] + [0] * 12})


class FindNodesTest(unittest.TestCase):
    def write_node(self, root, sysfs, dev, name, vendor="046D", uniq="", hid_name="MX Keys Mini", make_dev=True):
        device = root / sysfs / name / "device"
        device.mkdir(parents=True)
        (device / "uevent").write_text(
            "DRIVER=hid-generic\nHID_ID=0005:0000%s:0000B369\nHID_NAME=%s\nHID_UNIQ=%s\n"
            % (vendor, hid_name, uniq))
        if make_dev:
            (root / dev).mkdir(parents=True, exist_ok=True)
            (root / dev / name).write_bytes(b"")

    def test_a_logitech_node_is_found_by_vendor(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.write_node(root, "sys", "dev", "hidraw6", uniq="e4:5f:01")
            nodes = bridge.find_nodes(str(root / "sys"), str(root / "dev"))
            self.assertEqual(nodes, [
                {"path": str(root / "dev" / "hidraw6"), "identity": "e4:5f:01", "name": "MX Keys Mini"}])

    def test_other_vendors_and_nodes_without_a_dev_file_are_skipped(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.write_node(root, "sys", "dev", "hidraw6", vendor="046E")
            self.write_node(root, "sys", "dev", "hidraw7", make_dev=False)
            self.assertEqual(bridge.find_nodes(str(root / "sys"), str(root / "dev")), [])

    def test_the_name_is_the_identity_when_the_unique_id_is_empty(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.write_node(root, "sys", "dev", "hidraw6", uniq="")
            nodes = bridge.find_nodes(str(root / "sys"), str(root / "dev"))
            self.assertEqual(nodes[0]["identity"], "MX Keys Mini")

    def test_a_missing_sysfs_root_is_not_an_error(self):
        self.assertEqual(bridge.find_nodes("/nonexistent/hidraw", "/nonexistent/dev"), [])

    def test_nodes_open_read_only(self):
        with mock.patch.object(bridge.os, "open", return_value=7) as opened:
            self.assertEqual(bridge.open_readonly("/dev/hidraw6"), 7)
        opened.assert_called_once_with("/dev/hidraw6", os.O_RDONLY)
        with mock.patch.object(bridge.os, "open", side_effect=PermissionError):
            self.assertIsNone(bridge.open_readonly("/dev/hidraw6"))


class WatchTest(unittest.TestCase):
    def test_watch_exits_quietly_when_no_node_is_readable(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = io.StringIO()
            bridge.watch(sysfs_root=tmp + "/sys", dev_root=tmp + "/dev",
                         out=out, scan_interval=0, idle_rescans=2)
            self.assertEqual(out.getvalue(), "")

    def test_watch_reads_a_notification_from_a_fake_node(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            FindNodesTest().write_node(root, "sys", "dev", "hidraw6", uniq="e4:5f:01")
            (root / "dev" / "hidraw6").write_bytes(BACKLIGHT_NOTIFICATION)
            out = io.StringIO()
            nodes = bridge.find_nodes(str(root / "sys"), str(root / "dev"))
            # The regular file is always ready, and after it reaches EOF the
            # node is treated as gone; the second scan finds nothing and the
            # listener exits instead of reopening it forever.
            with mock.patch.object(bridge, "find_nodes", side_effect=[nodes, []]):
                bridge.watch(sysfs_root=str(root / "sys"), dev_root=str(root / "dev"),
                             out=out, scan_interval=0.01, idle_rescans=1)
            self.assertEqual(json.loads(out.getvalue().splitlines()[0])["payload"][1], 5)

    def test_watch_prints_an_answer_from_a_fake_node(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            FindNodesTest().write_node(root, "sys", "dev", "hidraw6", uniq="e4:5f:01")
            (root / "dev" / "hidraw6").write_bytes(BACKLIGHT_ANSWER)
            out = io.StringIO()
            nodes = bridge.find_nodes(str(root / "sys"), str(root / "dev"))
            with mock.patch.object(bridge, "find_nodes", side_effect=[nodes, []]):
                bridge.watch(sysfs_root=str(root / "sys"), dev_root=str(root / "dev"),
                             out=out, scan_interval=0.01, idle_rescans=1)
            line = json.loads(out.getvalue().splitlines()[0])
            self.assertTrue(line["answer"])
            self.assertEqual((line["feature"], line["function"]), (11, 2))

    def test_an_empty_scan_waits_before_the_next_one(self):
        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(bridge.time, "sleep") as sleeper:
            bridge.watch(sysfs_root=tmp + "/sys", dev_root=tmp + "/dev",
                         out=io.StringIO(), scan_interval=5, idle_rescans=2)
        sleeper.assert_called_once_with(5)

    def test_a_keyboard_report_does_not_desync_the_next_notification(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            FindNodesTest().write_node(root, "sys", "dev", "hidraw6", uniq="e4:5f:01")
            nodes = bridge.find_nodes(str(root / "sys"), str(root / "dev"))
            out = io.StringIO()
            keyboard = bytes.fromhex("0100001100000000")
            with mock.patch.object(bridge, "find_nodes", side_effect=[nodes, []]), \
                    mock.patch.object(bridge, "open_readonly", return_value=5), \
                    mock.patch.object(bridge, "_close_node"), \
                    mock.patch.object(bridge.select, "select", return_value=([5], [], [])), \
                    mock.patch.object(bridge.os, "read",
                                      side_effect=[keyboard, BACKLIGHT_NOTIFICATION, OSError()]):
                bridge.watch(sysfs_root=str(root / "sys"), dev_root=str(root / "dev"),
                             out=out, scan_interval=0.01, idle_rescans=1)
            lines = out.getvalue().splitlines()
            self.assertEqual(len(lines), 1)
            self.assertEqual(json.loads(lines[0])["payload"][1], 5)

    def test_the_watch_options_are_parsed_and_malformed_ones_refused(self):
        self.assertEqual(bridge.parse_watch_args([]), {"sysfs_root": bridge.SYSFS_HIDRAW, "dev_root": bridge.DEV_ROOT})
        self.assertEqual(bridge.parse_watch_args(["--sysfs", "/s", "--dev", "/d"]),
                         {"sysfs_root": "/s", "dev_root": "/d"})
        self.assertIsNone(bridge.parse_watch_args(["--sysfs"]))
        self.assertIsNone(bridge.parse_watch_args(["--nope", "/s"]))

    def test_the_main_command_dispatches_watch_with_the_roots(self):
        with mock.patch.object(bridge, "watch") as watcher:
            self.assertEqual(bridge.main(["watch", "--sysfs", "/s", "--dev", "/d"]), 0)
        watcher.assert_called_once_with(sysfs_root="/s", dev_root="/d")

    def test_a_malformed_watch_command_writes_no_json_and_exits_two(self):
        with mock.patch.object(bridge, "watch"), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(bridge.main(["watch", "--sysfs"]), 2)


if __name__ == "__main__":
    unittest.main()
