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

int main (string[] args) {
    Test.init (ref args);
    try {
        root = DirUtils.make_tmp ("activity-test-XXXXXX");
    } catch (GLib.Error e) {
        error ("%s", e.message);
    }
    Test.add_func ("/store/record-and-extend", test_record_and_extend);
    Test.add_func ("/store/popular-search-forget", test_popular_search_forget);
    Test.add_func ("/event/parse", test_parse);
    Test.add_func ("/caller/flatpak-info", test_flatpak_info);
    return Test.run ();
}
