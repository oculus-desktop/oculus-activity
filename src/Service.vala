/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* com.oculusdesktop.Activity1. Any app may record and read back what it recorded; the rest is for programs outside a
 * sandbox (the desktop's own). */
namespace Activity {
    [DBus (name = "com.oculusdesktop.Activity1.Error")]
    public errordomain Error {
        INVALID,
        REFUSED,
        FAILED
    }

    public struct Popular {
        public string url;
        public uint count;
    }

    [DBus (name = "com.oculusdesktop.Activity1")]
    public class Service : Object {
        /* More than a person does in a minute */
        private const int PER_MINUTE = 240;

        private Store store;
        private Settings settings;
        private Family family;
        private Recent recent;
        private DBusConnection bus;

        private HashTable<string, int> counts = new HashTable<string, int> (str_hash, str_equal);
        private int64 counted_since = 0;
        private uint changed_pending = 0;

        public signal void changed ();

        [DBus (visible = false)]
        public Service (DBusConnection bus, Store store, Settings settings, Family family, Recent recent) {
            this.bus = bus;
            this.store = store;
            this.settings = settings;
            this.family = family;
            this.recent = recent;

            recent.used.connect ((event) => {
                try {
                    keep (event);
                } catch (GLib.Error e) {
                    warning ("Could not record a recently used file: %s", e.message);
                }
            });
            settings.changed.connect (() => apply ());
            family.changed.connect (() => apply ());
            apply ();
        }

        /* Follows the switches: whose they are decides which way round */
        private void apply () {
            if (family.supervised) {
                settings.enforce (family.record);
            }
            recent.paused = !settings.record_files;
            announce ();
        }

        /* At most one signal for a burst */
        private void announce () {
            if (changed_pending == 0) {
                changed_pending = Timeout.add (250, () => {
                    changed_pending = 0;
                    changed ();
                    return Source.REMOVE;
                });
            }
        }

        private async Caller caller_of (BusName sender) throws GLib.Error {
            var reply = yield bus.call ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                                        "GetConnectionUnixProcessID", new Variant ("(s)", sender),
                                        new VariantType ("(u)"), DBusCallFlags.NONE, -1);
            uint pid;
            reply.get ("(u)", out pid);
            return Caller.of_process (pid);
        }

        private async void require_desktop (BusName sender) throws GLib.Error {
            if ((yield caller_of (sender)).sandboxed) {
                throw new Error.REFUSED ("Not for a sandboxed app");
            }
        }

        private void require_unmanaged () throws Error {
            if (family.supervised) {
                throw new Error.REFUSED ("This account's history is managed by a parent");
            }
        }

        private bool wanted (Event event) {
            var on = event.kind == "application" ? settings.record_apps : settings.record_files;
            return on && !settings.is_excluded (event.app);
        }

        private bool remembering (string kind) {
            return kind == "application" ? settings.record_apps : settings.record_files;
        }

        /* Stores an event whose time and app are already settled */
        private void keep (Event event) throws GLib.Error {
            if (!wanted (event)) {
                return;
            }
            store.record (event);
            announce ();
            // What the parent sees: things watched, visited and opened, not folders or app starts
            if (family.supervised && (event.kind == "video" || event.kind == "webpage" || event.kind == "file")) {
                var copy = event;
                if (event.url.has_prefix ("file:")) {
                    // The name, not where it is
                    copy = new Event () {
                        verb = event.verb, kind = event.kind, url = "", title = event.title, source = event.source,
                        app = event.app, app_name = event.app_name, seconds = event.seconds, time = event.time
                    };
                }
                copy.key = event.key;
                family.report.begin (copy);
            }
        }

        private bool too_many (string app) {
            var now = get_monotonic_time ();
            if (now - counted_since > 60 * TimeSpan.SECOND) {
                counts.remove_all ();
                counted_since = now;
            }
            var count = counts[app] + 1;
            counts[app] = count;
            return count > PER_MINUTE;
        }

        public async void record (HashTable<string, Variant> values, BusName sender) throws GLib.Error {
            var caller = yield caller_of (sender);
            Event event;
            try {
                event = Event.parse (values);
            } catch (EventError e) {
                throw new Error.INVALID (e.message);
            }
            // A sandboxed app is who its sandbox says. Others may name the app they act for (the window manager does).
            if (caller.sandboxed || event.app == "") {
                event.app = caller.app;
                event.app_name = "";
            }
            if (event.app == "") {
                throw new Error.REFUSED ("The app can't be told");
            }
            var shown = Caller.name_of (event.app);
            if (shown != "") {
                event.app_name = shown;
            }
            if (too_many (caller.app)) {
                throw new Error.REFUSED ("Too many events");
            }
            event.time = new DateTime.now_utc ().to_unix ();
            keep (event);
        }

        private static HashTable<string, Variant>[] tables (GenericArray<Event> events) {
            var result = new HashTable<string, Variant>[events.length];
            for (var i = 0; i < events.length; i++) {
                result[i] = events[i].to_table ();
            }
            return result;
        }

        public async HashTable<string, Variant>[] get_mine (int64 since, uint limit, BusName sender) throws GLib.Error {
            var caller = yield caller_of (sender);
            if (caller.app == "") {
                throw new Error.REFUSED ("The app can't be told");
            }
            return tables (store.list (since, int64.MAX, limit, caller.app));
        }

        public async HashTable<string, Variant>[] get_events (int64 from, int64 to, uint limit, BusName sender)
                throws GLib.Error {
            yield require_desktop (sender);
            return tables (store.list (from, to, limit));
        }

        public async Popular[] get_popular (string kind, int64 since, uint limit, BusName sender) throws GLib.Error {
            yield require_desktop (sender);
            // With history off, nothing is ranked or suggested from what it holds
            var found = remembering (kind) ? store.popular (kind, since, limit) : new GenericArray<Variant> ();
            var result = new Popular[found.length];
            for (var i = 0; i < found.length; i++) {
                string url;
                uint count;
                found[i].get ("(su)", out url, out count);
                result[i] = { url, count };
            }
            return result;
        }

        public async HashTable<string, Variant>[] search (string term, string kind, uint limit, BusName sender)
                throws GLib.Error {
            yield require_desktop (sender);
            return tables (remembering (kind) ? store.search (term, kind, limit) : new GenericArray<Event> ());
        }

        public void get_state (out bool record, out bool managed) throws GLib.Error {
            record = settings.record_files;
            managed = family.supervised;
        }

        public async string[] get_excluded (BusName sender) throws GLib.Error {
            yield require_desktop (sender);
            return settings.get_excluded ();
        }

        /* Leaving an app out also forgets what it did */
        public async void set_excluded (string[] apps, BusName sender) throws GLib.Error {
            yield require_desktop (sender);
            require_unmanaged ();
            settings.set_excluded (apps);
            foreach (unowned var app in apps) {
                store.forget_app (app);
            }
            announce ();
        }

        public async void clear (int64 from, int64 to, BusName sender) throws GLib.Error {
            yield require_desktop (sender);
            require_unmanaged ();
            store.clear (from, to);
            recent.clear (from, to);
            announce ();
        }
    }
}
