load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")
load("@build_bazel_rules_apple//apple:ios.bzl", "ios_unit_test")
load("@build_bazel_rules_apple//apple/testing/default_runner:ios_test_runner.bzl", "ios_test_runner")

swift_library(
    name = "SGProxyManager",
    module_name = "SGProxyManager",
    srcs = glob([
        "Sources/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        "//Swiftgram/SGBusinessCore:SGBusinessCore",
    ],
    visibility = [
        "//visibility:public",
    ],
)

swift_library(
    name = "SGProxyManagerTestsLib",
    testonly = True,
    srcs = glob([
        "Tests/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        ":SGProxyManager",
        "//Swiftgram/SGBusinessCore:SGBusinessCore",
    ],
)

ios_test_runner(
    name = "SGProxyManagerTestRunner",
    device_type = "iPhone 17",
    os_version = "26.5",
)

ios_unit_test(
    name = "SGProxyManagerTests",
    minimum_os_version = "15.0",
    runner = ":SGProxyManagerTestRunner",
    deps = [
        ":SGProxyManagerTestsLib",
    ],
    visibility = [
        "//visibility:public",
    ],
)
