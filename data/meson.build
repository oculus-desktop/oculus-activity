service_conf = configuration_data()
service_conf.set('libexecdir', libexecdir)

configure_file(
    input: 'com.oculusdesktop.Activity1.service.in',
    output: 'com.oculusdesktop.Activity1.service',
    configuration: service_conf,
    install_dir: datadir / 'dbus-1' / 'services'
)

# Running from sign-in, so that recently used files are noticed as they happen
configure_file(
    input: 'oculus-activityd.service.in',
    output: 'oculus-activityd.service',
    configuration: service_conf,
    install_dir: prefix / 'lib' / 'systemd' / 'user'
)

resources = gnome.compile_resources(
    'activity-resources',
    'activity.gresource.xml',
    c_name: 'activity'
)
