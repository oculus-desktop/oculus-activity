/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* The TinySPARQL database */
namespace Activity {
    public class Store : Object {
        public const int DAYS = 28;

        private const string PREFIXES = "PREFIX oa: <http://oculusdesktop.com/ontology/activity#> ";
        private const string EVENT_FIELDS =
            "SELECT ?time ?verb ?kind ?url ?title ?source ?app ?appName ?seconds WHERE { "
            + "?e a oa:ActivityEvent ; oa:time ?time ; oa:verb ?verb ; oa:app ?app ; oa:object ?o . "
            + "?o oa:kind ?kind ; oa:url ?url . "
            + "OPTIONAL { ?o oa:title ?title } OPTIONAL { ?o oa:source ?source } "
            + "OPTIONAL { ?e oa:appName ?appName } OPTIONAL { ?e oa:seconds ?seconds } ";

        public Tracker.Sparql.Connection connection { get; private set; }

        /* `directory` holds the database; `cache` the copy of the ontology it is made from */
        public Store (File directory, File cache) throws GLib.Error {
            var ontology = compose_ontology (cache);
            connection = Tracker.Sparql.Connection.@new (Tracker.Sparql.ConnectionFlags.NONE, directory, ontology);
        }

        /* TinySPARQL takes one directory: Nepomuk's files (part of the library) and ours */
        private static File compose_ontology (File cache) throws GLib.Error {
            var directory = cache.get_child ("ontology");
            try {
                directory.make_directory_with_parents ();
            } catch (IOError.EXISTS e) {
                // From an earlier run
            }
            var nepomuk = Tracker.Sparql.get_ontology_nepomuk ();
            var files = nepomuk.enumerate_children (FileAttribute.STANDARD_NAME, FileQueryInfoFlags.NONE);
            FileInfo? info;
            while ((info = files.next_file ()) != null) {
                copy (nepomuk.get_child (info.get_name ()), directory.get_child (info.get_name ()));
            }
            copy (File.new_for_uri ("resource:///com/oculusdesktop/Activity1/99-activity.ontology"),
                  directory.get_child ("99-activity.ontology"));
            return directory;
        }

        private static void copy (File from, File to) throws GLib.Error {
            var bytes = from.load_bytes ();
            to.replace_contents (bytes.get_data (), null, false, FileCreateFlags.PRIVATE, null);
        }

        private static string urn (string kind, string name) {
            return "urn:oa:%s:%s".printf (kind, Checksum.compute_for_string (ChecksumType.SHA256, name));
        }

        private static string rdf_class (string kind) {
            switch (kind) {
                case "video":
                    return "nfo:Video";
                case "webpage":
                    return "nfo:Website";
                case "folder":
                    return "nfo:Folder";
                case "application":
                    return "nfo:Software";
                default:
                    return "nfo:FileDataObject";
            }
        }

        private bool exists (string iri) throws GLib.Error {
            // The address is one of ours: a prefix and a checksum
            var cursor = connection.query (PREFIXES + "ASK { <" + iri + "> a oa:ActivityEvent }");
            var found = cursor.next () && cursor.get_boolean (0);
            cursor.close ();
            return found;
        }

        /* Records an event, or extends the one of the same app and key, which keeps its time */
        public void record (Event event) throws GLib.Error {
            var iri = event.key != "" ? urn ("event", event.app + "\n" + event.key) : "urn:oa:event:" + Uuid.string_random ();
            var is_new = event.key == "" || !exists (iri);

            var object = new Tracker.Resource (urn ("object", event.kind + "\n" + event.url));
            object.add_uri ("rdf:type", "oa:ActivityObject");
            object.add_uri ("rdf:type", rdf_class (event.kind));
            object.set_string ("oa:kind", event.kind);
            object.set_string ("oa:url", event.url);
            if (event.title != "") {
                object.set_string ("oa:title", event.title);
            }
            if (event.source != "") {
                object.set_string ("oa:source", event.source);
            }

            var resource = new Tracker.Resource (iri);
            resource.set_uri ("rdf:type", "oa:ActivityEvent");
            if (is_new) {
                resource.set_datetime ("oa:time", new DateTime.from_unix_utc (event.time));
            }
            resource.set_string ("oa:verb", event.verb);
            resource.set_string ("oa:app", event.app);
            if (event.app_name != "") {
                resource.set_string ("oa:appName", event.app_name);
            }
            resource.set_int64 ("oa:seconds", event.seconds);
            resource.set_take_relation ("oa:object", (owned) object);
            connection.update_resource (null, resource);
        }

        private static Event read (Tracker.Sparql.Cursor cursor) {
            var event = new Event () {
                verb = cursor.get_string (1) ?? "",
                kind = cursor.get_string (2) ?? "",
                url = cursor.get_string (3) ?? "",
                title = cursor.get_string (4) ?? "",
                source = cursor.get_string (5) ?? "",
                app = cursor.get_string (6) ?? "",
                app_name = cursor.get_string (7) ?? "",
                seconds = (uint) cursor.get_integer (8)
            };
            var time = new DateTime.from_iso8601 (cursor.get_string (0), null);
            event.time = time != null ? time.to_unix () : 0;
            return event;
        }

        private static GenericArray<Event> read_all (Tracker.Sparql.Statement statement) throws GLib.Error {
            var events = new GenericArray<Event> ();
            var cursor = statement.execute ();
            while (cursor.next ()) {
                events.add (read (cursor));
            }
            cursor.close ();
            return events;
        }

        /* A time as SPARQL writes it. One too far off to be a date means "no limit". */
        private static string literal (int64 seconds) {
            var time = new DateTime.from_unix_utc (seconds.clamp (0, 253402300799));
            return "\"%s\"^^xsd:dateTime".printf (time.format ("%Y-%m-%dT%H:%M:%SZ"));
        }

        /* Newest first: those from `from` up to (not including) `to`; `app` "" is every app */
        public GenericArray<Event> list (int64 from, int64 to, uint limit, string app = "") throws GLib.Error {
            var statement = connection.query_statement (
                PREFIXES + EVENT_FIELDS
                + "FILTER (?time >= " + literal (from) + " && ?time < " + literal (to)
                + (app != "" ? " && ?app = ~app" : "") + ") } "
                + "ORDER BY DESC(?time) LIMIT %u".printf (limit.clamp (1, 5000))
            );
            if (app != "") {
                statement.bind_string ("app", app);
            }
            return read_all (statement);
        }

        /* Addresses of one kind since a time, the most often first */
        public GenericArray<Variant> popular (string kind, int64 since, uint limit) throws GLib.Error {
            var statement = connection.query_statement (
                PREFIXES + "SELECT ?url (COUNT (?e) AS ?n) WHERE { "
                + "?e a oa:ActivityEvent ; oa:time ?time ; oa:object ?o . ?o oa:kind ~kind ; oa:url ?url . "
                + "FILTER (?time >= " + literal (since) + ") } "
                + "GROUP BY ?url ORDER BY DESC(?n) ?url LIMIT %u".printf (limit.clamp (1, 1000))
            );
            statement.bind_string ("kind", kind);
            var results = new GenericArray<Variant> ();
            var cursor = statement.execute ();
            while (cursor.next ()) {
                results.add (new Variant ("(su)", cursor.get_string (0), (uint) cursor.get_integer (1)));
            }
            cursor.close ();
            return results;
        }

        /* Addresses of one kind whose name or address has `term` in it, the most often first, each once */
        public GenericArray<Event> search (string term, string kind, uint limit) throws GLib.Error {
            var statement = connection.query_statement (
                PREFIXES + "SELECT (MAX (?time) AS ?last) (SAMPLE (?verb) AS ?v) ?kind ?url (SAMPLE (?title) AS ?t) "
                + "(SAMPLE (?source) AS ?s) (SAMPLE (?app) AS ?a) (SAMPLE (?appName) AS ?an) (COUNT (?e) AS ?n) WHERE { "
                + "?e a oa:ActivityEvent ; oa:time ?time ; oa:verb ?verb ; oa:app ?app ; oa:object ?o . "
                + "?o oa:kind ?kind ; oa:url ?url . "
                + "OPTIONAL { ?o oa:title ?title } OPTIONAL { ?o oa:source ?source } OPTIONAL { ?e oa:appName ?appName } "
                + "FILTER (?kind = ~kind && (CONTAINS (LCASE (COALESCE (?title, '')), LCASE (~term)) "
                + "|| CONTAINS (LCASE (?url), LCASE (~term)))) } "
                + "GROUP BY ?kind ?url ORDER BY DESC(?n) DESC(?last) LIMIT %u".printf (limit.clamp (1, 200))
            );
            statement.bind_string ("kind", kind);
            statement.bind_string ("term", term);
            return read_all (statement);
        }

        private void delete_where (string filter, string app) throws GLib.Error {
            var statement = connection.update_statement (
                PREFIXES + "DELETE { ?e a rdfs:Resource } WHERE { ?e a oa:ActivityEvent ; oa:time ?time ; oa:app ?app . "
                + filter + " }"
            );
            if (app != "") {
                statement.bind_string ("app", app);
            }
            statement.update ();
            connection.update (PREFIXES + "DELETE { ?o a rdfs:Resource } WHERE { ?o a oa:ActivityObject . "
                               + "FILTER (NOT EXISTS { ?e oa:object ?o }) }");
        }

        public void prune (int64 now) throws GLib.Error {
            delete_where ("FILTER (?time < " + literal (now - DAYS * 24 * 60 * 60) + ")", "");
        }

        public void forget_app (string app) throws GLib.Error {
            if (app == "") {
                return;
            }
            delete_where ("FILTER (?app = ~app)", app);
        }

        /* What was done from `from` up to (not including) `to` */
        public void clear (int64 from, int64 to) throws GLib.Error {
            delete_where ("FILTER (?time >= " + literal (from) + " && ?time < " + literal (to) + ")", "");
        }
    }
}
