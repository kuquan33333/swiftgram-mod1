load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")
load("@build_bazel_rules_apple//apple:ios.bzl", "ios_unit_test")
load("@build_bazel_rules_apple//apple/testing/default_runner:ios_test_runner.bzl", "ios_test_runner")

swift_library(
    name = "SGToolsCore",
    module_name = "SGToolsCore",
    srcs = glob(["Sources/**/*.swift"]),
    copts = ["-warnings-as-errors"],
    visibility = ["//visibility:public"],
)

swift_library(
    name = "SGToolsCoreTestsLib",
    testonly = True,
    srcs = glob(["Tests/**/*.swift"]),
    deps = [":SGToolsCore"],
)

ios_test_runner(
    name = "SGToolsCoreTestRunner",
    device_type = "iPhone 17",
    os_version = "27.1",
)

ios_unit_test(
    name = "SGToolsCoreTests",
    minimum_os_version = "15.0",
    runner = ":SGToolsCoreTestRunner",
    deps = [":SGToolsCoreTestsLib"],
    visibility = ["//visibility:public"],
)
