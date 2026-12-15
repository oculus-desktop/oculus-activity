# oculus-activity

The account's activity history on Oculus Desktop: what was watched, visited and opened, by which app and when.
It replaces Zeitgeist. `oculus-activityd` is a per-user D-Bus service (`com.oculusdesktop.Activity1`) over a
TinySPARQL database, and keeps 28 days.

## Recording

`Record (a{sv})`: `verb` (watched, visited, opened), `kind` (video, webpage, file, folder, application), `url`, and
optionally `title`, `source`, `seconds`, `key` (the same key extends the event) and `app` (a program outside a sandbox
naming the app it acts for). The time is the service's; a sandboxed app is named by its sandbox.

Files that apps add to GTK's recently used list are recorded without the app doing anything.

A Flatpak app needs `--talk-name=com.oculusdesktop.Activity1`, and gets only `Record` and `GetMine`.

## Reading

`GetMine`, and for programs outside a sandbox `GetEvents`, `GetPopular`, `Search`, `GetState`, `Clear (from, to)`,
`GetExcluded` and `SetExcluded`. The database is also served read-only with SPARQL as
`com.oculusdesktop.Activity1.Store`.

## Supervised accounts

With `oculus-family`, a supervised account's history is on unless the parent turns it off from their own device; the
account can't turn it off, clear it or leave apps out, and the parent gets a copy that it can't delete. The log here
is in the account's own folder: someone with a terminal in that account can delete it or stop the service.

## Building

    meson setup build && meson compile -C build && meson test -C build

The tests run on a private D-Bus session.

## What gets listed as an opened file

Only what reaches GTK's recent list. Files adds what it opens, in the name of the app it opens it with, and the file
chooser portal adds what is picked in the system's open dialog. Other apps list what they add themselves: Document
Viewer does; Code and Photos were seen not to, so a file they are given some other way (a command line, a browser's
download list) isn't listed. Two notes of one file by one app within a minute count as one opening.
