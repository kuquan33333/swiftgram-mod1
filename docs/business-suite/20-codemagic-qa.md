# Manual Codemagic QA and IPA

This alternative does not use GitHub Actions minutes. Keep main unchanged. No webhooks, automatic triggers or publishing destinations.

1. Connect the private repository kuquan33333/swiftgram-mod1 to a personal Codemagic account, select YAML configuration and branch upgrade/business-suite.
2. In application Environment variables, add TELEGRAM_API_ID and TELEGRAM_API_HASH as encrypted variables in group telegram_api. Use your own application credentials, never paste values into logs, git or chat. GitHub Secrets do not transfer automatically.
3. In Start new build select workflow Business Suite - Test + Build IPA on upgrade/business-suite. Use Mac mini M2, Xcode 27.1, debug_arm64; maximum build duration 120 minutes. Do not enable automatic triggers or paid billing without an explicit decision.
4. The workflow checks toolchain and dependencies, runs full SwiftPM XCTest and localization/syntax preflight, starts a dedicated iPhone 17 / iOS 27.0 simulator, runs native SGToolsCoreTests with explicit destination, then builds via the existing Make.py pipeline. Any failing step blocks later stages. Only the selected workflow builds.
5. Download Swiftgram.ipa and optional Swiftgram.DSYMs.zip from artifacts if successful. ci-logs contains preflight, native test and build logs where available. Existing repository QA signing configuration is reused, not production signing; an IPA artifact does not prove it is installable on a real iPhone or App Store ready.

Compatibility: Codemagic Xcode 27.1 image documentation lists iPhone 17 for iOS 27.0, not iOS 27.1. Use explicit simulator UUID rather than the runner's old default creation path. Native execution and device QA remain unverified. The 120-minute cap may prevent a full clean Bazel build; do not bypass failed tests. If it times out, inspect actual logs and remaining quota before another build. No persistent build cache is enabled in this first workflow, avoiding caching generated credentials and configuration. Build is run in CM_BUILD_DIR, not GitHub's canonical copy; native integration of this path is unverified.

References: https://docs.codemagic.io/specs-macos/xcode-27-1/ ; https://docs.codemagic.io/yaml-basic-configuration/yaml-getting-started/ ; https://docs.codemagic.io/yaml-basic-configuration/environment-variables/ ; https://docs.codemagic.io/billing/pricing/

Validation: YAML parsed with PyYAML and 5 structural assertions passed; script bash -n passed. Exact validated Git blob hashes: YAML 4cb9c41632209998ab0a794f9e2dc04a66e06f9c; script df9dc4c876831ce4b67ef863b9b72f203523b6da. This is static validation only. No Codemagic run, full current XCTest result, IPA, deployment or paid CI. GitHub Actions remains manual and quota-exhausted per user report.
