/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* The family service, where installed: whether a parent supervises this account, what they chose, and their copy of
 * what was done. The last answer is remembered, so that stopping that service does not lift supervision. */
namespace Activity {
    public class Family : Object {
        private const string NAME = "com.oculusdesktop.Family1";
        private const string PATH = "/com/oculusdesktop/Family1";

        private DBusConnection? bus = null;
        private string state_path;

        public bool supervised { get; private set; default = false; }
        public bool record { get; private set; default = true; }

        public signal void changed ();

        public Family (string state_dir) {
            state_path = Path.build_filename (state_dir, "supervision");
            try {
                string contents;
                FileUtils.get_contents (state_path, out contents);
                supervised = contents.has_prefix ("supervised");
                record = !contents.has_suffix ("off\n");
            } catch (FileError e) {
                // Never supervised
            }
        }

        public async void start () {
            try {
                bus = yield GLib.Bus.get (BusType.SYSTEM);
                bus.signal_subscribe (NAME, NAME, "ActivityStateChanged", PATH, null, DBusSignalFlags.NONE,
                                      () => refresh.begin ());
                yield refresh ();
            } catch (GLib.Error e) {
                debug ("No system bus: %s", e.message);
            }
        }

        public async void refresh () {
            if (bus == null) {
                return;
            }
            try {
                var reply = yield bus.call (NAME, PATH, NAME, "GetActivityState", null, new VariantType ("(bb)"),
                                            DBusCallFlags.NONE, -1);
                bool now_supervised, now_record;
                reply.get ("(bb)", out now_supervised, out now_record);
                supervised = now_supervised;
                record = !now_supervised || now_record;
                var line = "%s %s\n".printf (supervised ? "supervised" : "no", record ? "on" : "off");
                FileUtils.set_contents_full (state_path, line, -1, FileSetContentsFlags.CONSISTENT, 0600);
                changed ();
            } catch (GLib.Error e) {
                // Not installed, or not answering: keep what was last known
                debug ("The family service did not say: %s", e.message);
                changed ();
            }
        }

        public async void report (Event event) {
            if (bus == null) {
                return;
            }
            var values = event.to_table ();
            values["key"] = event.key;
            var builder = new VariantBuilder (new VariantType ("a{sv}"));
            foreach (unowned var name in values.get_keys_as_array ()) {
                builder.add ("{sv}", name, values[name]);
            }
            try {
                yield bus.call (NAME, PATH, NAME, "ReportActivity", new Variant ("(a{sv})", builder), null,
                                DBusCallFlags.NONE, -1);
            } catch (GLib.Error e) {
                debug ("Not passed to the family service: %s", e.message);
            }
        }
    }
}
