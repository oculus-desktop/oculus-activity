/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* GTK's lists of recently used files: the account's own, and the one each Flatpak app keeps in its own folder.
 * Entries newer than the last look become events. Nothing from before the first look is taken. */
namespace Activity {
    public class Recent : Object {
        private const string FILE = "recently-used.xbel";
        private const uint RESCAN_SECONDS = 30;
        /* Where a sandboxed app sees a file picked for it */
        private const string HOST_PATH = "xattr::document-portal.host-path";
        /* Notes of one file by one app this close together are one opening (microseconds) */
        private const int64 SAME_OPENING = 60 * TimeSpan.SECOND;

        private class Opening {
            public string key;
            public int64 at;
        }

        private File host_list;
        private File apps_dir;
        private string marks_path;
        private KeyFile marks = new KeyFile ();
        private HashTable<string, FileMonitor> monitors = new HashTable<string, FileMonitor> (str_hash, str_equal);
        private uint pending = 0;
        private HashTable<string, Opening> openings = new HashTable<string, Opening> (str_hash, str_equal);

        /* Set while history is off: entries are passed over */
        public bool paused { get; set; default = false; }

        public signal void used (Event event);

        public Recent (File data_dir, File home, string state_dir) {
            host_list = data_dir.get_child (FILE);
            apps_dir = home.get_child (".var").get_child ("app");
            marks_path = Path.build_filename (state_dir, "recent-marks");
            try {
                marks.load_from_file (marks_path, KeyFileFlags.NONE);
            } catch (GLib.Error e) {
                // First look
            }
        }

        public void start () {
            scan ();
            Timeout.add_seconds (RESCAN_SECONDS, () => {
                scan ();
                return Source.CONTINUE;
            });
        }

        private void queue () {
            if (pending == 0) {
                // GTK replaces the file: let it finish
                pending = Timeout.add (500, () => {
                    pending = 0;
                    scan ();
                    return Source.REMOVE;
                });
            }
        }

        private void watch (File directory) {
            var path = directory.get_path ();
            if (path in monitors || !directory.query_exists ()) {
                return;
            }
            try {
                var monitor = directory.monitor_directory (FileMonitorFlags.WATCH_MOVES);
                monitor.changed.connect ((file, other, type) => {
                    if (file.get_basename () == FILE || (other != null && other.get_basename () == FILE)) {
                        queue ();
                    }
                });
                monitors[path] = monitor;
            } catch (IOError e) {
                debug ("Not watching %s: %s", path, e.message);
            }
        }

        public void scan () {
            watch (host_list.get_parent ());
            read (host_list, "");
            try {
                var apps = apps_dir.enumerate_children (FileAttribute.STANDARD_NAME + "," + FileAttribute.STANDARD_TYPE,
                                                        FileQueryInfoFlags.NOFOLLOW_SYMLINKS);
                FileInfo? info;
                while ((info = apps.next_file ()) != null) {
                    if (info.get_file_type () != FileType.DIRECTORY) {
                        continue;
                    }
                    var data = apps_dir.get_child (info.get_name ()).get_child ("data");
                    watch (data);
                    read (data.get_child (FILE), info.get_name ());
                }
            } catch (GLib.Error e) {
                debug ("%s", e.message);
            }
        }

        private int64 mark (string key, string name, int64 fallback) {
            try {
                return marks.get_int64 (key, name);
            } catch (GLib.Error e) {
                return fallback;
            }
        }

        /* `sandbox` is the Flatpak the list belongs to, or "" for the account's own */
        private void read (File list, string sandbox) {
            var group = sandbox != "" ? sandbox : "host";
            var now = new DateTime.now_utc ().to_unix () * 1000000;
            var since = mark (group, "since", -1);
            if (since < 0) {
                /* A list not seen before. One belonging to an app that appeared after the first look is all new */
                since = marks.has_group ("host") ? mark ("host", "first", now) : now;
                marks.set_int64 (group, "since", since);
                if (group == "host") {
                    marks.set_int64 (group, "first", since);
                }
                save ();
            }

            var bookmarks = new BookmarkFile ();
            try {
                bookmarks.load_from_file (list.get_path ());
            } catch (GLib.Error e) {
                return;
            }

            var newest = since;
            foreach (unowned var uri in bookmarks.get_uris ()) {
                try {
                    foreach (unowned var name in bookmarks.get_applications (uri)) {
                        string exec;
                        uint count;
                        DateTime stamp;
                        bookmarks.get_application_info (uri, name, out exec, out count, out stamp);
                        var at = stamp.to_unix () * 1000000 + stamp.get_microsecond ();
                        if (at <= since) {
                            continue;
                        }
                        newest = int64.max (newest, at);
                        if (!paused) {
                            var event = make (uri, name, exec, sandbox, bookmarks);
                            if (event != null) {
                                event.time = at / 1000000;
                                event.key = key_for (group, uri, event.app, at);
                                used (event);
                            }
                        }
                    }
                } catch (GLib.Error e) {
                    debug ("%s", e.message);
                }
            }
            if (newest != since) {
                marks.set_int64 (group, "since", newest);
                save ();
            }
        }

        /* Files notes what it opens in an app and that app may note it again a moment later: that is one opening */
        private string key_for (string group, string uri, string app, int64 at) {
            var what = "%s %s %s".printf (group, uri, app);
            var last = openings[what];
            if (last == null || at - last.at > SAME_OPENING) {
                last = new Opening () {
                    key = ("recent:%s %s %" + int64.FORMAT).printf (group, uri, at)
                };
                openings[what] = last;
            }
            last.at = at;
            return last.key;
        }

        private Event? make (string uri, string app_name, string exec, string sandbox, BookmarkFile bookmarks) {
            var scheme = Uri.parse_scheme (uri);
            if (scheme == null) {
                return null;
            }
            var event = new Event () {
                verb = "opened",
                kind = "file",
                url = uri,
                app = sandbox,
                app_name = Event.clean (app_name)
            };

            if (scheme == "http" || scheme == "https") {
                event.verb = "visited";
                event.kind = "webpage";
            } else if (scheme == "file") {
                var file = File.new_for_uri (uri);
                try {
                    var info = file.query_info (HOST_PATH, FileQueryInfoFlags.NONE);
                    var real = info.get_attribute_string (HOST_PATH);
                    if (real != null) {
                        file = File.new_for_path (real);
                        event.url = file.get_uri ();
                    }
                } catch (GLib.Error e) {
                    // Gone: the address as written will do
                }
                // An app's own files are not something the person opened
                if (file.has_prefix (apps_dir)) {
                    return null;
                }
            }

            try {
                // Most entries have none, which is not an error
                string? title = bookmarks.get_title (uri);
                event.title = title != null ? Event.clean (title) : "";
            } catch (GLib.Error e) {
                event.title = "";
            }
            if (event.title == "") {
                event.title = Event.clean (Filename.display_basename (File.new_for_uri (event.url).get_basename () ?? ""));
            }
            if (event.app == "") {
                // "'gimp-3.0 %u'": the program is the best there is to go on
                var program = exec.replace ("'", "").split (" ")[0];
                event.app = Path.get_basename (program);
            }
            var shown = Caller.name_of (event.app);
            if (shown != "") {
                event.app_name = shown;
            }
            return event;
        }

        private void save () {
            try {
                FileUtils.set_contents_full (marks_path, marks.to_data (), -1, FileSetContentsFlags.CONSISTENT, 0600);
            } catch (GLib.Error e) {
                warning ("Could not remember what was seen: %s", e.message);
            }
        }

        /* Takes the entries of that time out of the lists themselves, as Clear History does */
        public void clear (int64 from, int64 to) {
            string[] lists = { host_list.get_path () };
            try {
                var apps = apps_dir.enumerate_children (FileAttribute.STANDARD_NAME, FileQueryInfoFlags.NONE);
                FileInfo? info;
                while ((info = apps.next_file ()) != null) {
                    lists += apps_dir.get_child (info.get_name ()).get_child ("data").get_child (FILE).get_path ();
                }
            } catch (GLib.Error e) {
                debug ("%s", e.message);
            }
            foreach (unowned var path in lists) {
                if (!FileUtils.test (path, FileTest.IS_REGULAR)) {
                    continue;
                }
                try {
                    var bookmarks = new BookmarkFile ();
                    bookmarks.load_from_file (path);
                    var removed = false;
                    foreach (unowned var uri in bookmarks.get_uris ()) {
                        var used = bookmarks.get_modified_date_time (uri).to_unix ();
                        if (used >= from && used < to) {
                            bookmarks.remove_item (uri);
                            removed = true;
                        }
                    }
                    if (removed) {
                        bookmarks.to_file (path);
                    }
                } catch (GLib.Error e) {
                    warning ("Could not clear %s: %s", path, e.message);
                }
            }
        }
    }
}
