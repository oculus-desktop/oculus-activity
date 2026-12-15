activity_sources = files(
    'Caller.vala',
    'Event.vala',
    'Store.vala',
    'Recent.vala',
    'Settings.vala',
    'Family.vala',
    'Service.vala',
)

daemon = executable(
    'oculus-activityd',
    activity_sources,
    'Main.vala',
    resources,
    dependencies: deps,
    install: true,
    install_dir: libexecdir
)
