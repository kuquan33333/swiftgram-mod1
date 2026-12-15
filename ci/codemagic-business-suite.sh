#!/usr/bin/env bash
set -euo pipefail
# Do not enable xtrace: the native configuration contains app credentials.
cd "${CM_BUILD_DIR:?Codemagic checkout directory missing}"
export BAZEL_USER_ROOT="$HOME/.sg-business-bazel"
mkdir -p ci-logs

case "${1:-}" in
  prepare)
    if [[ "${CM_BRANCH:-}" != upgrade/business-suite ]]; then
      echo 'Select the upgrade/business-suite branch.' >&2
      exit 1
    fi
    [[ "$(uname -m)" == arm64 ]] || { echo 'Apple Silicon required.' >&2; exit 1; }
    required_xcode="$(python3 -c 'import json; print(json.load(open("versions.json"))["xcode"])')"
    installed_xcode="$(xcodebuild -version | sed -n '1s/^Xcode //p')"
    [[ "$installed_xcode" == "$required_xcode" ]] || { echo "Xcode $required_xcode required; found $installed_xcode." >&2; exit 1; }
    xcode-select -p
    xcodebuild -version
    xcrun simctl list runtimes available
    xcrun simctl list devicetypes
    [[ -n "${TELEGRAM_API_ID:-}" && -n "${TELEGRAM_API_HASH:-}" ]] || { echo 'Configure both Telegram variables in the telegram_api group.' >&2; exit 1; }
    # Codemagic normally clones recursively. Ensure all pinned dependencies exist.
    git submodule sync --recursive
    git submodule update --init --recursive
    if [[ "$(git rev-parse --is-shallow-repository)" == true ]]; then
      git fetch --unshallow
    fi
    git rev-parse HEAD
    df -h .
    ;;
  core)
    python3 Swiftgram/SGToolsCore/verify-local.py 2>&1 | tee ci-logs/preflight.log
    ;;
  native)
    # Preserve the repository's existing QA build configuration. Never publish.
    python3 build-system/Make/ImportCertificates.py --path build-system/fake-codesigning/certs
    umask 077
    python3 - <<'PY'
import json, os
from pathlib import Path
api_id, api_hash = os.environ['TELEGRAM_API_ID'], os.environ['TELEGRAM_API_HASH']
if not api_id.isascii() or not api_id.isdecimal() or int(api_id) <= 0 or not api_hash.strip():
    raise SystemExit('Invalid Telegram application credentials format')
config = {
    'bundle_id': 'app.swiftgram.mod', 'api_id': api_id, 'api_hash': api_hash,
    'team_id': 'C67CF9S4VU', 'app_center_id': '0',
    'is_internal_build': 'false', 'is_appstore_build': 'true',
    'appstore_id': '686449807', 'app_specific_url_scheme': 'sgmod',
    'premium_iap_product_id': '', 'enable_siri': False, 'enable_icloud': False,
    'sg_config': ''
}
p = Path('build-system/ci-configuration.json')
p.write_text(json.dumps(config), encoding='utf-8')
p.chmod(0o600)
PY
    rc_backup="$(mktemp)"
    cp .bazelrc "$rc_backup"
    sim_id=''
    cleanup() {
      status=$?
      trap - EXIT
      cp "$rc_backup" .bazelrc || status=1
      rm -f "$rc_backup"
      if [[ -n "$sim_id" ]]; then
        if [[ "$status" != 0 ]]; then xcrun simctl list devices available || true; fi
        xcrun simctl shutdown "$sim_id" || true
        xcrun simctl delete "$sim_id" || true
      fi
      if [[ "$status" != 0 ]]; then rm -f build-system/ci-configuration.json; fi
      exit "$status"
    }
    trap cleanup EXIT
    # Xcode 27.1 Codemagic image lists iPhone 17 with iOS 27.0.
    sim_id="$(xcrun simctl create "SGToolsCore-CI-${CM_BUILD_ID:-local}" 'iPhone 17' 'com.apple.CoreSimulator.SimRuntime.iOS-27-0')"
    if ! [[ "$sim_id" =~ ^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$ ]]; then
      sim_id=''; echo 'Invalid simulator UUID.' >&2; exit 1
    fi
    xcrun simctl boot "$sim_id"
    python3 -c 'import subprocess,sys; subprocess.run(["xcrun","simctl","bootstatus",sys.argv[1],"-b"],check=True,timeout=240)' "$sim_id"
    printf '\ntest --test_arg=--destination=platform=ios_simulator,id=%s\n' "$sim_id" >> .bazelrc
    python3 -u build-system/Make/Make.py \
      --bazelUserRoot="$BAZEL_USER_ROOT" test \
      --configurationPath=build-system/ci-configuration.json \
      --codesigningInformationPath=build-system/fake-codesigning \
      --target=//Swiftgram/SGToolsCore:SGToolsCoreTests 2>&1 | tee ci-logs/test.log
    ;;
  ipa)
    trap 'rm -f build-system/ci-configuration.json' EXIT
    [[ -f build-system/ci-configuration.json ]] || { echo 'Native test configuration missing.' >&2; exit 1; }
    case "${BUILD_CONFIG:-debug_arm64}" in debug_arm64|release_arm64) ;; *) echo 'Unsupported build configuration.' >&2; exit 1;; esac
    export APP_VERSION="$(python3 -c 'import json; print(json.load(open("versions.json"))["app"])')"
    export BUILD_NUMBER="$(( $(git rev-list --count HEAD) + $(cat build_number_offset) ))"
    python3 -u build-system/Make/Make.py \
      --bazelUserRoot="$BAZEL_USER_ROOT" build \
      --configurationPath=build-system/ci-configuration.json \
      --codesigningInformationPath=build-system/fake-codesigning \
      --configuration="${BUILD_CONFIG:-debug_arm64}" \
      --buildNumber="$BUILD_NUMBER" \
      --outputBuildArtifactsPath=build/artifacts 2>&1 | tee ci-logs/build.log
    test -s build/artifacts/Swiftgram.ipa
    python3 ci/verify-ipa-icons.py build/artifacts/Swiftgram.ipa 2>&1 | tee ci-logs/icons.log
    if [[ -d build/artifacts/DSYMs && -n "$(ls -A build/artifacts/DSYMs)" ]]; then
      (cd build/artifacts && zip -qr Swiftgram.DSYMs.zip DSYMs)
    fi
    ls -lh build/artifacts/Swiftgram.ipa
    ;;
  *) echo 'Usage: prepare|core|native|ipa' >&2; exit 2;;
esac
