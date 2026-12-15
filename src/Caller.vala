/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* Who is on the other end of a call. A Flatpak app talks through a proxy that has the app's /.flatpak-info, as the
 * portals rely on; anything else runs outside a sandbox. */
namespace Activity {
    public class Caller : Object {
        public bool sandboxed = true;
        /* The Flatpak's ID, or the program's name */
        public string app = "";

        public static string? parse_flatpak_info (string contents) {
            var info = new KeyFile ();
            try {
                info.load_from_data (contents, contents.length, KeyFileFlags.NONE);
                return info.get_string ("Application", "name");
            } catch (GLib.Error e) {
                return null;
            }
        }

        public static Caller of_process (uint pid) {
            var caller = new Caller ();
            var path = "/proc/%u/root/.flatpak-info".printf (pid);
            try {
                string contents;
                FileUtils.get_contents (path, out contents);
                caller.app = parse_flatpak_info (contents) ?? "";
                return caller;
            } catch (FileError e) {
                // Not there: outside a sandbox. Anything else: it can't be told, so it is treated as inside one
                if (!(e is FileError.NOENT)) {
                    return caller;
                }
            }
            try {
                caller.app = Path.get_basename (FileUtils.read_link ("/proc/%u/exe".printf (pid)));
                caller.sandboxed = false;
            } catch (FileError e) {
                debug ("%s", e.message);
            }
            return caller;
        }

        /* The name an app is shown under, or "" */
        public static string name_of (string app) {
            var id = app.has_suffix (".desktop") ? app : app + ".desktop";
            var info = new DesktopAppInfo (id);
            if (info != null) {
                return info.get_display_name ();
            }
            // Exported by a Flatpak installed where this process was not told to look
            foreach (unowned var root in new string[] {
                Path.build_filename (Environment.get_user_data_dir (), "flatpak", "exports", "share"),
                "/var/lib/flatpak/exports/share"
            }) {
                var file = new KeyFile ();
                try {
                    file.load_from_file (Path.build_filename (root, "applications", id), KeyFileFlags.NONE);
                    return file.get_locale_string ("Desktop Entry", "Name");
                } catch (GLib.Error e) {
                    // Not there
                }
            }
            return "";
        }
    }
}
