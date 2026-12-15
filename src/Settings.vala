/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* Whether to record, and which apps are left out. The switches are the ones GTK itself follows for its list of
 * recently used files. */
namespace Activity {
    public class Settings : Object {
        private const string FILES = "remember-recent-files";
        private const string APPS = "remember-app-usage";

        private GLib.Settings privacy = new GLib.Settings ("org.gnome.desktop.privacy");
        private string excluded_path;
        private GenericSet<string> excluded = new GenericSet<string> (str_hash, str_equal);

        public signal void changed ();

        public Settings (string state_dir) {
            excluded_path = Path.build_filename (state_dir, "excluded-apps");
            try {
                string contents;
                FileUtils.get_contents (excluded_path, out contents);
                foreach (unowned var line in contents.split ("\n")) {
                    if (line != "") {
                        excluded.add (line);
                    }
                }
            } catch (FileError e) {
                if (!(e is FileError.NOENT)) {
                    warning ("Could not read the excluded apps: %s", e.message);
                }
            }
            privacy.changed[FILES].connect (() => changed ());
            privacy.changed[APPS].connect (() => changed ());
        }

        public bool record_files {
            get { return privacy.get_boolean (FILES); }
        }

        public bool record_apps {
            get { return privacy.get_boolean (APPS); }
        }

        /* A supervised account's switches are its parent's */
        public void enforce (bool record) {
            foreach (unowned var key in new string[] { FILES, APPS }) {
                if (privacy.get_boolean (key) != record) {
                    privacy.set_boolean (key, record);
                }
            }
        }

        public bool is_excluded (string app) {
            return app in excluded;
        }

        public string[] get_excluded () {
            string[] apps = {};
            var iterator = excluded.iterator ();
            unowned string? app;
            while ((app = iterator.next_value ()) != null) {
                apps += app;
            }
            return apps;
        }

        public void set_excluded (string[] apps) throws GLib.Error {
            var set = new GenericSet<string> (str_hash, str_equal);
            var builder = new StringBuilder ();
            foreach (unowned var app in apps) {
                if (app != "" && !("\n" in app) && !(app in set)) {
                    set.add (app);
                    builder.append (app + "\n");
                }
            }
            FileUtils.set_contents_full (excluded_path, builder.str, -1, FileSetContentsFlags.CONSISTENT, 0600);
            excluded = set;
            changed ();
        }
    }
}
