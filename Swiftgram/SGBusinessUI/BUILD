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
    linkopts = [
        "-framework",
        "CoreImage",
        "-framework",
        "PhotosUI",
        "-framework",
        "UniformTypeIdentifiers",
    ],
    deps = [
        "//Swiftgram/SGBusinessCore:SGBusinessCore",
        "//Swiftgram/SGAIEngine:SGAIEngine",
        "//Swiftgram/SGUnifiedInbox:SGUnifiedInbox",
        "//Swiftgram/SGSwiftUI:SGSwiftUI",
        "//submodules/Display:Display",
        "//submodules/LegacyUI:LegacyUI",
        "//submodules/TelegramPresentationData:TelegramPresentationData",
    ],
    visibility = [
        "//visibility:public",
    ],
)
