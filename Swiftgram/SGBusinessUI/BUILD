load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")

swift_library(
    name = "SGBusinessUI",
    module_name = "SGBusinessUI",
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
