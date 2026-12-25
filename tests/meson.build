store_test = executable(
    'store-test',
    activity_sources,
    'StoreTest.vala',
    resources,
    dependencies: deps,
    build_by_default: false
)
test('store', store_test)

# The service on a bus of its own, with a stand-in family service; nothing of the session running the tests is touched
test(
    'service',
    find_program('python3'),
    args: [files('test-service.py'), daemon],
    timeout: 120
)
