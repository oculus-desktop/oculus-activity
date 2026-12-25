#!/usr/bin/env python3
"""The service end to end, on a private bus that also plays the system bus, with a stand-in family service."""

import os
import subprocess
import sys
import tempfile
import time
import unittest
from datetime import datetime, timezone

BINARY = None


def run_outer():
    """Starts this file again inside a bus and directories of its own."""
    with tempfile.TemporaryDirectory(prefix="activity-") as root:
        env = dict(os.environ)
        for name, sub in (("XDG_RUNTIME_DIR", "run"), ("XDG_DATA_HOME", "data"), ("XDG_CACHE_HOME", "cache"),
                          ("XDG_STATE_HOME", "state"), ("XDG_CONFIG_HOME", "config"), ("HOME", "home")):
            env[name] = os.path.join(root, sub)
            os.makedirs(env[name], mode=0o700)
        env["GSETTINGS_BACKEND"] = "keyfile"
        env["ACTIVITY_TEST_INNER"] = "1"
        for name in ("DISPLAY", "WAYLAND_DISPLAY", "DBUS_SESSION_BUS_ADDRESS"):
            env.pop(name, None)
        script = 'export DBUS_SYSTEM_BUS_ADDRESS="$DBUS_SESSION_BUS_ADDRESS"; exec "$@"'
        return subprocess.call(["dbus-run-session", "--", "sh", "-c", script, "sh",
                                sys.executable, os.path.abspath(__file__), BINARY], env=env)


FAMILY_XML = """
<node><interface name="com.oculusdesktop.Family1">
  <method name="GetActivityState"><arg type="b" direction="out"/><arg type="b" direction="out"/></method>
  <method name="ReportActivity"><arg type="a{sv}" direction="in"/></method>
  <signal name="ActivityStateChanged"/>
</interface></node>
"""


class ServiceTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        from gi.repository import Gio, GLib
        cls.Gio, cls.GLib = Gio, GLib
        cls.bus = Gio.bus_get_sync(Gio.BusType.SESSION)
        cls.supervised, cls.parent_on = False, True
        cls.reports = []

        node = Gio.DBusNodeInfo.new_for_xml(FAMILY_XML)

        def call(_conn, _sender, _path, _iface, method, args, invocation):
            if method == "GetActivityState":
                invocation.return_value(GLib.Variant("(bb)", (cls.supervised, cls.parent_on)))
            else:
                cls.reports.append(args.unpack()[0])
                invocation.return_value(None)

        cls.bus.register_object("/com/oculusdesktop/Family1", node.interfaces[0], call)
        Gio.bus_own_name_on_connection(cls.bus, "com.oculusdesktop.Family1", Gio.BusNameOwnerFlags.NONE)
        cls.spin(0.2)
        cls.daemon = subprocess.Popen([BINARY])
        for _ in range(100):
            cls.spin(0.1)
            if cls.bus.call_sync("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                                 "NameHasOwner", GLib.Variant("(s)", ("com.oculusdesktop.Activity1",)),
                                 None, 0, -1, None).unpack()[0]:
                break
        cls.spin(0.5)

    @classmethod
    def tearDownClass(cls):
        cls.daemon.terminate()
        # Asked to stop, it ends in the ordinary way
        assert cls.daemon.wait(timeout=10) == 0

    @classmethod
    def spin(cls, seconds):
        context = cls.GLib.MainContext.default()
        until = time.monotonic() + seconds
        while time.monotonic() < until:
            context.iteration(False)
            time.sleep(0.01)

    def call(self, method, parameters=None, name="com.oculusdesktop.Activity1"):
        # Asynchronous, so that the stand-in in this process can answer meanwhile
        result = []
        self.bus.call(name, "/com/oculusdesktop/Activity1", "com.oculusdesktop.Activity1", method, parameters,
                      None, 0, 10000, None, lambda bus, res: result.append(res))
        while not result:
            self.GLib.MainContext.default().iteration(True)
        value = self.bus.call_finish(result[0])
        return value.unpack() if value else None

    def record(self, **values):
        table = {}
        for key, value in values.items():
            table[key] = self.GLib.Variant("u" if key == "seconds" else "s", value)
        self.call("Record", self.GLib.Variant("(a{sv})", (table,)))

    def events(self):
        return self.call("GetEvents", self.GLib.Variant("(xxu)", (0, 2 ** 40, 100)))[0]

    def privacy(self, key, value=None):
        settings = self.Gio.Settings.new("org.gnome.desktop.privacy")
        if value is None:
            return settings.get_boolean(key)
        settings.set_boolean(key, value)
        self.Gio.Settings.sync()
        self.spin(0.5)

    def recent(self, path, name, when=None):
        from gi.repository import GLib
        os.makedirs(os.path.dirname(path), exist_ok=True)
        bookmarks = GLib.BookmarkFile()
        if os.path.exists(path):
            bookmarks.load_from_file(path)
        uri = "file://" + os.path.join(os.environ["HOME"], "Documents", name)
        bookmarks.set_mime_type(uri, "text/plain")
        stamp = GLib.DateTime.new_from_unix_utc(int(time.time()) + (when or 0))
        bookmarks.set_application_info(uri, "Editor", "'editor %u'", 1, stamp)
        bookmarks.to_file(path)

    def test_1_record_and_read(self):
        self.record(verb="watched", kind="video", url="https://example.org/v", title="One", key="a", seconds=5)
        self.record(verb="watched", kind="video", url="https://example.org/v", title="One", key="a", seconds=9)
        events = self.events()
        self.assertEqual([(e["title"], e["seconds"]) for e in events], [("One", 9)])
        # A program outside a sandbox is named for itself unless it names the app it acts for
        self.assertTrue(events[0]["app"].startswith("python"))
        self.record(verb="opened", kind="application", url="application://a.desktop", app="a.desktop")
        popular = self.call("GetPopular", self.GLib.Variant("(sxu)", ("application", 0, 10)))[0]
        self.assertEqual(popular, [("application://a.desktop", 1)])
        found = self.call("Search", self.GLib.Variant("(ssu)", ("one", "video", 10)))[0]
        self.assertEqual(len(found), 1)
        self.assertEqual(len(self.call("GetMine", self.GLib.Variant("(xu)", (0, 10)))[0]), 1)
        with self.assertRaises(self.GLib.Error):
            self.record(verb="watched", kind="video", url="javascript:x")

    def test_2_recent_files(self):
        data = os.environ["XDG_DATA_HOME"]
        self.spin(1)
        self.recent(os.path.join(data, "recently-used.xbel"), "host.txt", 5)
        self.recent(os.path.join(os.environ["HOME"], ".var/app/org.example.App/data/recently-used.xbel"),
                    "sandbox.txt", 6)
        # A new app folder is found at the next look
        self.spin(32)
        found = {e["title"]: e["app"] for e in self.events() if e["kind"] == "file"}
        self.assertEqual(found, {"host.txt": "editor", "sandbox.txt": "org.example.App"})
        # Files notes the opening and the app notes it again: one event, and a later opening is another
        for when in (10, 12, 200):
            self.recent(os.path.join(data, "recently-used.xbel"), "twice.txt", when)
            self.spin(1.5)
        self.assertEqual(len([e for e in self.events() if e["title"] == "twice.txt"]), 2)

    def test_3_off_and_exclude_and_clear(self):
        self.record(verb="visited", kind="folder", url="file:///home/kid/Planets", title="Planets")
        search = self.GLib.Variant("(ssu)", ("plan", "folder", 10))
        popular = self.GLib.Variant("(sxu)", ("folder", 0, 10))
        self.assertEqual(len(self.call("Search", search)[0]), 1)
        self.privacy("remember-recent-files", False)
        # What was recorded before is kept, but no longer ranked or suggested
        self.assertEqual(self.call("Search", search)[0], [])
        self.assertEqual(self.call("GetPopular", popular)[0], [])
        self.record(verb="visited", kind="webpage", url="https://example.org/off")
        self.assertFalse(any(e["url"].endswith("/off") for e in self.events()))
        self.assertEqual(self.call("GetState"), (False, False))
        self.privacy("remember-recent-files", True)
        self.call("SetExcluded", self.GLib.Variant("(as)", (["x.App"],)))
        self.record(verb="visited", kind="webpage", url="https://example.org/x", app="x.App")
        self.assertFalse(any(e["app"] == "x.App" for e in self.events()))
        self.call("Clear", self.GLib.Variant("(xx)", (0, 2 ** 40)))
        self.assertEqual(self.events(), [])

    def test_4_supervised(self):
        cls = type(self)
        cls.supervised, cls.parent_on = True, True
        self.privacy("remember-recent-files", False)
        self.bus.emit_signal(None, "/com/oculusdesktop/Family1", "com.oculusdesktop.Family1",
                             "ActivityStateChanged", None)
        self.spin(1)
        # The parent left it on: it is on again, and stays on when the child turns it off
        self.assertTrue(self.privacy("remember-recent-files"))
        self.privacy("remember-recent-files", False)
        self.spin(0.5)
        self.assertTrue(self.privacy("remember-recent-files"))
        self.assertEqual(self.call("GetState"), (True, True))
        for method, parameters in (("Clear", self.GLib.Variant("(xx)", (0, 2 ** 40))), ("SetExcluded", self.GLib.Variant("(as)", (["x"],)))):
            with self.assertRaises(self.GLib.Error):
                self.call(method, parameters)

        cls.reports.clear()
        self.record(verb="opened", kind="file", url="file:///home/kid/secret/plan.txt", title="plan.txt")
        self.record(verb="visited", kind="folder", url="file:///home/kid/secret", title="secret")
        self.spin(0.5)
        self.assertEqual([(r["title"], r["url"]) for r in cls.reports], [("plan.txt", "")])

        cls.parent_on = False
        self.bus.emit_signal(None, "/com/oculusdesktop/Family1", "com.oculusdesktop.Family1",
                             "ActivityStateChanged", None)
        self.spin(1)
        self.assertFalse(self.privacy("remember-recent-files"))
        self.assertEqual(self.call("GetState"), (False, True))

    def test_5_no_longer_supervised(self):
        cls = type(self)
        cls.supervised = False
        self.bus.emit_signal(None, "/com/oculusdesktop/Family1", "com.oculusdesktop.Family1",
                             "ActivityStateChanged", None)
        self.spin(1)
        self.assertFalse(self.call("GetState")[1])
        self.privacy("remember-recent-files", True)
        self.call("Clear", self.GLib.Variant("(xx)", (0, 2 ** 40)))
        # What is left out is listed back and its history forgotten
        self.record(verb="visited", kind="webpage", url="https://example.org/y", app="y.App")
        self.call("SetExcluded", self.GLib.Variant("(as)", (["y.App", "", "y.App"],)))
        self.assertEqual(self.call("GetExcluded")[0], ["y.App"])
        self.assertEqual(self.events(), [])
        self.call("SetExcluded", self.GLib.Variant("(as)", ([],)))
        refused = 0
        for n in range(260):
            try:
                self.record(verb="visited", kind="webpage", url="https://example.org/%d" % n)
            except self.GLib.Error as error:
                self.assertIn("Too many events", error.message)
                refused += 1
        # One program gets 240 a minute, counting what it sent earlier in that minute
        self.assertGreaterEqual(refused, 20)
        self.call("Clear", self.GLib.Variant("(xx)", (0, 2 ** 40)))


if __name__ == "__main__":
    BINARY = sys.argv[1]
    if "ACTIVITY_TEST_INNER" not in os.environ:
        sys.exit(run_outer())
    unittest.main(argv=sys.argv[:1], verbosity=2)
