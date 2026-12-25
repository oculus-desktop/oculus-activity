/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* The account's activity history. The database is also readable with SPARQL on com.oculusdesktop.Activity1.Store,
 * from a connection of its own: a sandboxed app allowed to talk to the service's name can't reach it through it. */
namespace Activity {
    private const uint PRUNE_SECONDS = 6 * 60 * 60;

    private static string private_dir (string base_dir) {
        var path = Path.build_filename (base_dir, "oculus-activity");
        DirUtils.create_with_parents (path, 0700);
        return path;
    }

    private static int main (string[] args) {
        var loop = new MainLoop ();
        var status = 0;
        try {
            var state = private_dir (Environment.get_user_state_dir ());
            var data = File.new_for_path (private_dir (Environment.get_user_data_dir ()));
            var store = new Store (data.get_child ("db"),
                                   File.new_for_path (private_dir (Environment.get_user_cache_dir ())));
            store.prune (new DateTime.now_utc ().to_unix ());
            Timeout.add_seconds (PRUNE_SECONDS, () => {
                try {
                    store.prune (new DateTime.now_utc ().to_unix ());
                } catch (GLib.Error e) {
                    warning ("Could not forget old history: %s", e.message);
                }
                return Source.CONTINUE;
            });

            var bus = GLib.Bus.get_sync (BusType.SESSION);
            var store_bus = new DBusConnection.for_address_sync (
                GLib.BusType.SESSION.get_address_sync (),
                DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION
            );
            var endpoint = new Tracker.EndpointDBus (store.connection, store_bus, null);
            endpoint.readonly = true;
            GLib.Bus.own_name_on_connection (store_bus, "com.oculusdesktop.Activity1.Store", BusNameOwnerFlags.NONE);

            var settings = new Settings (state);
            var family = new Family (state);
            var recent = new Recent (File.new_for_path (Environment.get_user_data_dir ()),
                                     File.new_for_path (Environment.get_home_dir ()), state);
            var service = new Service (bus, store, settings, family, recent);
            bus.register_object ("/com/oculusdesktop/Activity1", service);
            GLib.Bus.own_name_on_connection (bus, "com.oculusdesktop.Activity1", BusNameOwnerFlags.NONE, null, () => {
                status = 1;
                loop.quit ();
            });

            // Whose switches these are is settled before anything is taken from the recent files
            family.start.begin ((obj, res) => {
                family.start.end (res);
                recent.start ();
            });
            // Stopped by the session: leave the loop, so that the program ends in the ordinary way
            Unix.signal_add (ProcessSignal.TERM, () => {
                loop.quit ();
                return Source.REMOVE;
            });
            loop.run ();
        } catch (GLib.Error e) {
            printerr ("oculus-activityd: %s\n", e.message);
            return 1;
        }
        return status;
    }
}
