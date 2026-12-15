project(
    'com.oculusdesktop.activity',
    'vala', 'c',
    version: '27.0',
    license: 'GPL-3.0-or-later',
    meson_version: '>= 0.61'
)

gnome = import('gnome')

prefix = get_option('prefix')
libexecdir = prefix / get_option('libexecdir')
datadir = prefix / get_option('datadir')

deps = [
    dependency('glib-2.0', version: '>=2.74'),
    dependency('gobject-2.0'),
    dependency('gio-2.0'),
    dependency('gio-unix-2.0'),
    dependency('tracker-sparql-3.0', version: '>=3.5'),
]

subdir('data')
subdir('src')
subdir('tests')
