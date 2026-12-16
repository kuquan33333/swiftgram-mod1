load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")
load("@build_bazel_rules_apple//apple:ios.bzl", "ios_unit_test")
load("@build_bazel_rules_apple//apple/testing/default_runner:ios_test_runner.bzl", "ios_test_runner")

swift_library(
    name = "SGBusinessApp",
    module_name = "SGBusinessApp",
    srcs = glob([
        "Sources/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    linkopts = [
        "-framework",
        "AuthenticationServices",
        "-framework",
        "LocalAuthentication",
        "-framework",
        "UserNotifications",
    ],
    deps = [
        "//Swiftgram/SGBusinessCore:SGBusinessCore",
        "//Swiftgram/SGBusinessStorage:SGBusinessStorage",
        "//Swiftgram/SGBusinessUI:SGBusinessUI",
        "//Swiftgram/SGUnifiedInbox:SGUnifiedInbox",
        "//Swiftgram/SGProxyManager:SGProxyManager",
        "//Swiftgram/SGZaloWeb:SGZaloWeb",
        "//Swiftgram/SGFacebookPage:SGFacebookPage",
        "//Swiftgram/SGAIEngine:SGAIEngine",
    ],
    visibility = [
        "//visibility:public",
    ],
)

swift_library(
    name = "SGBusinessAppTestsLib",
    testonly = True,
    srcs = glob([
        "Tests/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        ":SGBusinessApp",
        "//Swiftgram/SGBusinessCore:SGBusinessCore",
        "//Swiftgram/SGUnifiedInbox:SGUnifiedInbox",
        "//Swiftgram/SGFacebookPage:SGFacebookPage",
        "//Swiftgram/SGAIEngine:SGAIEngine",
    ],
)

ios_test_runner(
    name = "SGBusinessAppTestRunner",
    device_type = "iPhone 17",
    os_version = "26.5",
)

ios_unit_test(
    name = "SGBusinessAppTests",
    minimum_os_version = "15.0",
    runner = ":SGBusinessAppTestRunner",
    deps = [
        ":SGBusinessAppTestsLib",
    ],
    visibility = [
        "//visibility:public",
    ],
)
