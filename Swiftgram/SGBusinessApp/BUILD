load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")

swift_library(
    name = "SGBusinessApp",
    module_name = "SGBusinessApp",
    srcs = glob([
        "Sources/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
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
