using Activity;

[CCode (cname = "g_assert_cmpint", cheader_filename = "glib.h")]
extern void assert_cmpint64 (int64 n1, CompareOperator cmp, int64 n2);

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
        assert_cmpint (events.length, CompareOperator.EQ, 1);
        // Extended: more seconds, the time it began
        assert_cmpuint (events[0].seconds, CompareOperator.EQ, 40);
        assert_cmpint64 (events[0].time, CompareOperator.EQ, 1000000000);
        assert_cmpstr (events[0].title, CompareOperator.EQ, "A video");
        assert_cmpstr (events[0].app, CompareOperator.EQ, "test.App");

        store.record (event ("video", "https://example.org/v", "A video", 1000000200));
        assert_cmpint (store.list (0, int64.MAX, 10).length, CompareOperator.EQ, 2);
        assert_cmpint (store.list (1000000001, int64.MAX, 10).length, CompareOperator.EQ, 1);
        assert_cmpint (store.list (0, int64.MAX, 10, "other.App").length, CompareOperator.EQ, 0);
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
        assert_cmpint (popular.length, CompareOperator.EQ, 2);
        string url;
        uint count;
        popular[0].get ("(su)", out url, out count);
        assert_cmpstr (url, CompareOperator.EQ, "file:///home/a/Music");
        assert_cmpuint (count, CompareOperator.EQ, 2);
        assert_cmpint (store.popular ("folder", 1002, 10).length, CompareOperator.EQ, 1);

        var found = store.search ("PHOTO", "folder", 10);
        assert_cmpint (found.length, CompareOperator.EQ, 1);
        assert_cmpstr (found[0].title, CompareOperator.EQ, "Photos");
        // What is typed is text, not part of the query
        assert_cmpint (store.search ("'\") } #", "folder", 10).length, CompareOperator.EQ, 0);

        store.prune (1000 + Store.DAYS * 86400 + 2);
        assert_cmpint (store.list (0, int64.MAX, 10).length, CompareOperator.EQ, 2);
        store.forget_app ("test.App");
        assert_cmpint (store.list (0, int64.MAX, 10).length, CompareOperator.EQ, 0);

        store.record (event ("webpage", "https://example.org/", "x", 5000));
        store.clear (0, 5000);
        assert_cmpint (store.list (0, int64.MAX, 10).length, CompareOperator.EQ, 1);
        store.clear (0, int64.MAX);
        assert_cmpint (store.list (0, int64.MAX, 10).length, CompareOperator.EQ, 0);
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
    assert_true (parses (table ("watched", "video", "https://example.org/v")));
    assert_true (parses (table ("opened", "application", "application://a.desktop")));
    assert_false (parses (table ("liked", "video", "https://example.org/v")));
    assert_false (parses (table ("visited", "webpage", "javascript:alert(1)")));
    assert_false (parses (table ("visited", "webpage", "file:///etc/passwd")));
    assert_false (parses (table ("opened", "file", "")));

    var values = table ("watched", "video", "https://example.org/v");
    values["title"] = "two\nlines";
    values["seconds"] = "soon";
    assert_false (parses (values));
    values["seconds"] = new Variant.uint32 (uint.MAX);
    try {
        var parsed = Event.parse (values);
        assert_cmpstr (parsed.title, CompareOperator.EQ, "two lines");
        assert_cmpuint (parsed.seconds, CompareOperator.EQ, 86400);
    } catch (EventError e) {
        error ("%s", e.message);
    }
}

static void test_flatpak_info () {
    assert_cmpstr (Caller.parse_flatpak_info ("[Application]\nname=org.example.App\n"), CompareOperator.EQ, "org.example.App");
    assert_null (Caller.parse_flatpak_info ("nonsense"));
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
        assert_cmpint (seen.length, CompareOperator.EQ, 0);

        list_recent (list, "https://example.org/page", "A\tpage", now + 10);
        list_recent (list, "file:///srv/My%20notes.txt", null, now + 20);
        recent.scan ();
        assert_cmpint (seen.length, CompareOperator.EQ, 2);
        var by_kind = new HashTable<string, Event> (str_hash, str_equal);
        seen.foreach ((event) => by_kind[event.kind] = event);
        assert_cmpstr (by_kind["webpage"].verb, CompareOperator.EQ, "visited");
        assert_cmpstr (by_kind["webpage"].title, CompareOperator.EQ, "A page");
        assert_cmpstr (by_kind["file"].verb, CompareOperator.EQ, "opened");
        assert_cmpstr (by_kind["file"].title, CompareOperator.EQ, "My notes.txt");
        assert_cmpstr (by_kind["file"].app, CompareOperator.EQ, "editor");
        assert_cmpint64 (by_kind["file"].time, CompareOperator.EQ, now + 20);

        // Seen once, also by the next run of the service
        var again = new Recent (File.new_for_path (data), File.new_build_filename (root, "recent", "home"), state);
        var more = 0;
        again.used.connect (() => more++);
        again.scan ();
        assert_cmpint (more, CompareOperator.EQ, 0);

        // What comes while history is off is passed over for good
        again.paused = true;
        list_recent (list, "file:///srv/private.txt", null, now + 30);
        again.scan ();
        again.paused = false;
        again.scan ();
        assert_cmpint (more, CompareOperator.EQ, 0);

        again.clear (now + 15, now + 25);
        var bookmarks = new BookmarkFile ();
        bookmarks.load_from_file (list);
        assert_false (bookmarks.has_item ("file:///srv/My%20notes.txt"));
        assert_true (bookmarks.has_item ("https://example.org/page"));
        assert_true (bookmarks.has_item ("file:///srv/private.txt"));
    } catch (GLib.Error e) {
        error ("%s", e.message);
    }
}

/* Supervision is remembered when the family service says nothing */
static void test_family_remembered () {
    var state = Path.build_filename (root, "family");
    DirUtils.create_with_parents (state, 0700);
    var fresh = new Family (state);
    assert_false (fresh.supervised);
    assert_true (fresh.record);
    try {
        FileUtils.set_contents (Path.build_filename (state, "supervision"), "supervised off\n");
    } catch (FileError e) {
        error ("%s", e.message);
    }
    var family = new Family (state);
    assert_true (family.supervised);
    assert_false (family.record);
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
    assert_cmpstr (Caller.name_of ("org.example.Exported"), CompareOperator.EQ, "Exported App");
    assert_cmpstr (Caller.name_of ("org.example.Missing.desktop"), CompareOperator.EQ, "");
}

static void remove_tree (string path) {
    try {
        new Subprocess (SubprocessFlags.NONE, "rm", "-rf", path).wait_check ();
    } catch (GLib.Error e) {
        error ("%s", e.message);
    }
}

/* A folder of its own for each case that writes files */
private class Fixture {
    private unowned TestFunc body;
    private string? folder = null;

    public Fixture (TestFunc body) {
        this.body = body;
    }

    public void set_up () {
        try {
            folder = DirUtils.make_tmp ("activity-case-XXXXXX");
        } catch (GLib.Error e) {
            error ("%s", e.message);
        }
        root = folder;
    }

    public void run () {
        body ();
    }

    public void tear_down () {
        if (folder != null) {
            remove_tree (folder);
            folder = null;
        }
    }
}

static GenericArray<Fixture> fixtures;

static void add (TestSuite suite, string name, TestFunc body) {
    var fixture = new Fixture (body);
    fixtures.add (fixture);
    suite.add (new TestCase (name, fixture.set_up, (TestFixtureFunc) fixture.run, fixture.tear_down));
}

int main (string[] args) {
    string data_home;
    try {
        data_home = DirUtils.make_tmp ("activity-test-XXXXXX");
    } catch (GLib.Error e) {
        error ("%s", e.message);
    }
    /* GLib reads it once for the whole process */
    Environment.set_variable ("XDG_DATA_HOME", Path.build_filename (data_home, "xdg-data"), true);
    Test.init (ref args);

    fixtures = new GenericArray<Fixture> ();
    var store = new TestSuite ("store");
    add (store, "record-and-extend", test_record_and_extend);
    add (store, "popular-search-forget", test_popular_search_forget);
    TestSuite.get_root ().add_suite ((owned) store);
    var recent = new TestSuite ("recent");
    add (recent, "scan-and-clear", test_recent);
    TestSuite.get_root ().add_suite ((owned) recent);
    var family = new TestSuite ("family");
    add (family, "remembered", test_family_remembered);
    TestSuite.get_root ().add_suite ((owned) family);

    Test.add_func ("/event/parse", test_parse);
    Test.add_func ("/caller/flatpak-info", test_flatpak_info);
    Test.add_func ("/caller/app-names", test_app_names);
    var status = Test.run ();
    remove_tree (data_home);
    return status;
}
