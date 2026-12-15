/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* One thing done: the form it has on the bus, a dictionary of the names below */
namespace Activity {
    public errordomain EventError {
        INVALID
    }

    public class Event : Object {
        public const string[] VERBS = { "watched", "visited", "opened" };
        public const string[] KINDS = { "video", "webpage", "file", "folder", "application" };

        private const int MAX_URL = 4096;
        private const int MAX_TEXT = 500;
        private const uint MAX_SECONDS = 24 * 60 * 60;

        public string verb = "";
        public string kind = "";
        public string url = "";
        public string title = "";
        public string source = "";
        public string app = "";
        public string app_name = "";
        /* The app's own name for this event, so that it can be extended */
        public string key = "";
        public uint seconds = 0;
        /* Seconds since 1970; set by the service */
        public int64 time = 0;

        private static string text (HashTable<string, Variant> values, string name, int limit) throws EventError {
            var value = values[name];
            if (value == null) {
                return "";
            }
            if (!value.is_of_type (VariantType.STRING)) {
                throw new EventError.INVALID ("%s must be text".printf (name));
            }
            unowned var text = value.get_string ();
            if (text.length > limit) {
                if (name == "url") {
                    throw new EventError.INVALID ("The address is too long");
                }
                // Cut at a character
                var end = limit;
                while (end > 0 && (text[end] & 0xc0) == 0x80) {
                    end--;
                }
                return clean (text.substring (0, end));
            }
            return clean (text);
        }

        /* One line without control characters */
        public static string clean (string text) {
            var builder = new StringBuilder ();
            unichar c;
            for (var i = 0; text.get_next_char (ref i, out c);) {
                builder.append_unichar (c.iscntrl () ? ' ' : c);
            }
            return builder.str.strip ();
        }

        private static bool address_fits (string kind, string url) {
            var scheme = Uri.parse_scheme (url);
            switch (kind) {
                case "webpage":
                    return scheme == "http" || scheme == "https";
                case "video":
                    return scheme == "http" || scheme == "https" || scheme == "file";
                case "file":
                case "folder":
                    return scheme != null && scheme != "application";
                case "application":
                    return scheme == "application";
                default:
                    return false;
            }
        }

        public static Event parse (HashTable<string, Variant> values) throws EventError {
            var event = new Event () {
                verb = text (values, "verb", MAX_TEXT),
                kind = text (values, "kind", MAX_TEXT),
                url = text (values, "url", MAX_URL),
                title = text (values, "title", MAX_TEXT),
                source = text (values, "source", MAX_TEXT),
                app = text (values, "app", MAX_TEXT),
                app_name = text (values, "app-name", MAX_TEXT),
                key = text (values, "key", MAX_TEXT)
            };
            if (!(event.verb in VERBS)) {
                throw new EventError.INVALID ("Unknown verb");
            }
            if (!(event.kind in KINDS)) {
                throw new EventError.INVALID ("Unknown kind");
            }
            if (event.url == "" || !address_fits (event.kind, event.url)) {
                throw new EventError.INVALID ("That address does not fit the kind");
            }
            var seconds = values["seconds"];
            if (seconds != null) {
                if (!seconds.is_of_type (VariantType.UINT32)) {
                    throw new EventError.INVALID ("seconds must be an unsigned integer");
                }
                event.seconds = uint.min (seconds.get_uint32 (), MAX_SECONDS);
            }
            return event;
        }

        public HashTable<string, Variant> to_table () {
            var values = new HashTable<string, Variant> (str_hash, str_equal);
            values["verb"] = verb;
            values["kind"] = kind;
            values["url"] = url;
            values["title"] = title;
            values["source"] = source;
            values["app"] = app;
            values["app-name"] = app_name;
            values["seconds"] = new Variant.uint32 (seconds);
            values["time"] = new Variant.int64 (time);
            return values;
        }
    }
}
