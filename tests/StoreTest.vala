using Activity;

static string root;

static Store open_store (string name) {
    try {
        return new Store (File.new_build_filename (root, name, "db"), File.new_build_filename (root, name, "cache"));
    } catch (GLib.Error e) {
        error ("%s", e.message);
    }
}

static Event event (string kind, string url, string title, int64 time, string key = "", uint seconds = 0) {
    return new Event () {
        verb = kind == "video" ? "watched" : "visited", kind = kind, url = url, title = title, app = "test.App",
        app_name = "Test", time = time, key = key, seconds = seconds
    };
}

static void test_record_and_extend () {
    var store = open_store ("extend");
    try {
        store.record (event ("video", "https://example.org/v", "A video", 1000000000, "k", 10));
        store.record (event ("video", "https://example.org/v", "A video", 1000000100, "k", 40));
        var events = store.list (0, int64.MAX, 10);
        assert (events.length == 1);
        // Extended: more seconds, the time it began
        assert (events[0].seconds == 40);
        assert (events[0].time == 1000000000);
        assert (events[0].title == "A video");
        assert (events[0].app == "test.App");

        store.record (event ("video", "https://example.org/v", "A video", 1000000200));
        assert (store.list (0, int64.MAX, 10).length == 2);
        assert (store.list (1000000001, int64.MAX, 10).length == 1);
        assert (store.list (0, int64.MAX, 10, "other.App").length == 0);
    } catch (GLib.Error e) {
        error ("%s", e.message);
    }
}

static void test_popular_search_forget () {
    var store = open_store ("popular");
    try {
        store.record (event ("folder", "file:///home/a/Photos", "Photos", 1000));
        store.record (event ("folder", "file:///home/a/Music", "Music", 1001));
        store.record (event ("folder", "file:///home/a/Music", "Music", 1002));
        store.record (event ("webpage", "https://example.org/photos", "Photos online", 1003));

        var popular = store.popular ("folder", 0, 10);
        assert (popular.length == 2);
        string url;
        uint count;
        popular[0].get ("(su)", out url, out count);
        assert (url == "file:///home/a/Music" && count == 2);
        assert (store.popular ("folder", 1002, 10).length == 1);

        var found = store.search ("PHOTO", "folder", 10);
        assert (found.length == 1 && found[0].title == "Photos");
        // What is typed is text, not part of the query
        assert (store.search ("'\") } #", "folder", 10).length == 0);

        store.prune (1000 + Store.DAYS * 86400 + 2);
        assert (store.list (0, int64.MAX, 10).length == 2);
        store.forget_app ("test.App");
        assert (store.list (0, int64.MAX, 10).length == 0);

        store.record (event ("webpage", "https://example.org/", "x", 5000));
        store.clear (0, 5000);
        assert (store.list (0, int64.MAX, 10).length == 1);
        store.clear (0, int64.MAX);
        assert (store.list (0, int64.MAX, 10).length == 0);
    } catch (GLib.Error e) {
        error ("%s", e.message);
    }
}

static HashTable<string, Variant> table (string verb, string kind, string url) {
    var values = new HashTable<string, Variant> (str_hash, str_equal);
    values["verb"] = verb;
    values["kind"] = kind;
    values["url"] = url;
    return values;
}

static bool parses (HashTable<string, Variant> values) {
    try {
        Event.parse (values);
        return true;
    } catch (EventError e) {
        return false;
    }
}

static void test_parse () {
    assert (parses (table ("watched", "video", "https://example.org/v")));
    assert (parses (table ("opened", "application", "application://a.desktop")));
    assert (!parses (table ("liked", "video", "https://example.org/v")));
    assert (!parses (table ("visited", "webpage", "javascript:alert(1)")));
    assert (!parses (table ("visited", "webpage", "file:///etc/passwd")));
    assert (!parses (table ("opened", "file", "")));

    var values = table ("watched", "video", "https://example.org/v");
    values["title"] = "two\nlines";
    values["seconds"] = "soon";
    assert (!parses (values));
    values["seconds"] = new Variant.uint32 (uint.MAX);
    try {
        var parsed = Event.parse (values);
        assert (parsed.title == "two lines");
        assert (parsed.seconds == 86400);
    } catch (EventError e) {
        error ("%s", e.message);
    }
}

static void test_flatpak_info () {
    assert (Caller.parse_flatpak_info ("[Application]\nname=org.example.App\n") == "org.example.App");
    assert (Caller.parse_flatpak_info ("nonsense") == null);
}

static void list_recent (string path, string uri, string? title, int64 at) throws GLib.Error {
    DirUtils.create_with_parents (Path.get_dirname (path), 0700);
    var bookmarks = new BookmarkFile ();
    if (FileUtils.test (path, FileTest.EXISTS)) {
        bookmarks.load_from_file (path);
    }
    bookmarks.set_mime_type (uri, "text/plain");
    if (title != null) {
        bookmarks.set_title (uri, title);
    }
    var stamp = new DateTime.from_unix_utc (at);
    bookmarks.set_application_info (uri, "Editor", "'editor %u'", 1, stamp);
    bookmarks.set_modified_date_time (uri, stamp);
    bookmarks.to_file (path);
}

/* What the lists of recently used files turn into, and clearing them */
static void test_recent () {
    var data = Path.build_filename (root, "recent", "data");
    var state = Path.build_filename (root, "recent", "state");
    var list = Path.build_filename (data, "recently-used.xbel");
    DirUtils.create_with_parents (state, 0700);
    var now = new DateTime.now_utc ().to_unix ();
    try {
        list_recent (list, "file:///srv/before.txt", null, now - 500);
        var recent = new Recent (File.new_for_path (data), File.new_build_filename (root, "recent", "home"), state);
        var seen = new GenericArray<Event> ();
        recent.used.connect ((event) => seen.add (event));
        recent.scan ();
        // Nothing from before the first look
        assert (seen.length == 0);

        list_recent (list, "https://example.org/page", "A\tpage", now + 10);
        list_recent (list, "file:///srv/My%20notes.txt", null, now + 20);
        recent.scan ();
        assert (seen.length == 2);
        var by_kind = new HashTable<string, Event> (str_hash, str_equal);
        seen.foreach ((event) => by_kind[event.kind] = event);
        assert (by_kind["webpage"].verb == "visited" && by_kind["webpage"].title == "A page");
        assert (by_kind["file"].verb == "opened" && by_kind["file"].title == "My notes.txt");
        assert (by_kind["file"].app == "editor" && by_kind["file"].time == now + 20);

        // Seen once, also by the next run of the service
        var again = new Recent (File.new_for_path (data), File.new_build_filename (root, "recent", "home"), state);
        var more = 0;
        again.used.connect (() => more++);
        again.scan ();
        assert (more == 0);

        // What comes while history is off is passed over for good
        again.paused = true;
        list_recent (list, "file:///srv/private.txt", null, now + 30);
        again.scan ();
        again.paused = false;
        again.scan ();
        assert (more == 0);

        again.clear (now + 15, now + 25);
        var bookmarks = new BookmarkFile ();
        bookmarks.load_from_file (list);
        assert (!bookmarks.has_item ("file:///srv/My%20notes.txt"));
        assert (bookmarks.has_item ("https://example.org/page"));
        assert (bookmarks.has_item ("file:///srv/private.txt"));
    } catch (GLib.Error e) {
        error ("%s", e.message);
    }
}

/* Supervision is remembered when the family service says nothing */
static void test_family_remembered () {
    var state = Path.build_filename (root, "family");
    DirUtils.create_with_parents (state, 0700);
    var fresh = new Family (state);
    assert (!fresh.supervised && fresh.record);
    try {
        FileUtils.set_contents (Path.build_filename (state, "supervision"), "supervised off\n");
    } catch (FileError e) {
        error ("%s", e.message);
    }
    var family = new Family (state);
    assert (family.supervised && !family.record);
}

static void test_app_names () {
    var applications = Path.build_filename (Environment.get_user_data_dir (), "flatpak", "exports", "share",
                                            "applications");
    DirUtils.create_with_parents (applications, 0700);
    try {
        FileUtils.set_contents (Path.build_filename (applications, "org.example.Exported.desktop"),
                                "[Desktop Entry]\nType=Application\nName=Exported App\nExec=true\n");
    } catch (FileError e) {
        error ("%s", e.message);
    }
    assert (Caller.name_of ("org.example.Exported") == "Exported App");
    assert (Caller.name_of ("org.example.Missing.desktop") == "");
}

int main (string[] args) {
    try {
        root = DirUtils.make_tmp ("activity-test-XXXXXX");
    } catch (GLib.Error e) {
        error ("%s", e.message);
    }
    Environment.set_variable ("XDG_DATA_HOME", Path.build_filename (root, "xdg-data"), true);
    Test.init (ref args);
    Test.add_func ("/store/record-and-extend", test_record_and_extend);
    Test.add_func ("/store/popular-search-forget", test_popular_search_forget);
    Test.add_func ("/event/parse", test_parse);
    Test.add_func ("/caller/flatpak-info", test_flatpak_info);
    Test.add_func ("/recent/scan-and-clear", test_recent);
    Test.add_func ("/family/remembered", test_family_remembered);
    Test.add_func ("/caller/app-names", test_app_names);
    return Test.run ();
}
