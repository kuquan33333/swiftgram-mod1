#!/usr/bin/env bash
set -euo pipefail
# Do not enable xtrace: the native configuration contains app credentials.
cd "${CM_BUILD_DIR:?Codemagic checkout directory missing}"
export BAZEL_USER_ROOT="$HOME/.sg-business-bazel"
mkdir -p ci-logs

# Only the device build uses this cache; simulator actions stay in the ephemeral root.
export BAZEL_DISK_CACHE="$HOME/.sg-business-release-disk-cache-v3"
export BAZEL_CACHE_ARCHIVE="$HOME/.sg-business-release-cache-archive-v3"

if [[ "${CM_BRANCH:-}" != upgrade/business-suite ]]; then
  echo 'Select the upgrade/business-suite branch.' >&2
  exit 1
fi

configure_native() {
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
}

device_build() {
  case "${BUILD_CONFIG:-release_arm64}" in debug_arm64|release_arm64) ;; *) echo 'Unsupported build configuration.' >&2; return 1;; esac
  export APP_VERSION="$(python3 -c 'import json; print(json.load(open("versions.json"))["app"])')"
  export BUILD_NUMBER="$(( $(git rev-list --count HEAD) + $(cat build_number_offset) ))"
  mkdir -p "$BAZEL_DISK_CACHE"
  # Keep the complete working cache during the build. The private archive has
  # a hard quota check; idle GC is not relied upon to finish before teardown.
  printf '\nbuild --experimental_disk_cache_gc_max_size=8000M\nbuild --experimental_disk_cache_gc_idle_delay=0s\n' >> .bazelrc
  python3 -u build-system/Make/Make.py \
    --bazelUserRoot="$BAZEL_USER_ROOT" --cacheDir="$BAZEL_DISK_CACHE" build \
    --configurationPath=build-system/ci-configuration.json \
    --codesigningInformationPath=build-system/fake-codesigning \
    --configuration="${BUILD_CONFIG:-release_arm64}" \
    --buildNumber="$BUILD_NUMBER" --bazelProfile=ci-logs/device-profile.json.gz "$@"
}

device_cleanup() {
  status=$?
  trap - EXIT
  cp "$device_rc_backup" .bazelrc || status=1
  rm -f "$device_rc_backup" build-system/ci-configuration.json
  if [[ -d "$BAZEL_DISK_CACHE" ]]; then du -sh "$BAZEL_DISK_CACHE" || true; fi
  # Codemagic only persists a cache after a successful workflow. Do not spend
  # more CI minutes compressing a failed build or change its exit status.
  if [[ "$status" == 0 ]]; then
    bazel_version="$(python3 -c 'import json; print(json.load(open("versions.json"))["bazel"].split(":")[0])')" || bazel_version=''
    bazel_bin="build-input/bazel-${bazel_version}-darwin-arm64"
    if [[ -x "$bazel_bin" ]] && "$bazel_bin" --output_user_root="$BAZEL_USER_ROOT" shutdown; then
      if ! python3 ci/bazel-cache-archive.py save "$BAZEL_DISK_CACHE" "$BAZEL_CACHE_ARCHIVE" "$cache_fingerprint" 2>&1 | tee -a ci-logs/cache.log; then
        echo 'WARNING: cache archive not saved; QA result unchanged.'
      fi
    else
      echo 'WARNING: Bazel shutdown failed; skip cache archive.'
    fi
  fi
  exit "$status"
}

device_prepare() {
  device_rc_backup="$(mktemp)"
  cp .bazelrc "$device_rc_backup"
  trap device_cleanup EXIT
  cache_fingerprint="$( { cat versions.json; xcodebuild -version; xcrun --sdk iphoneos --show-sdk-version; sw_vers -buildVersion; uname -m; printf '%s\n' "${BUILD_CONFIG:-release_arm64}"; } | shasum -a 256 | cut -d ' ' -f 1)"
  if ! python3 ci/bazel-cache-archive.py restore "$BAZEL_DISK_CACHE" "$BAZEL_CACHE_ARCHIVE" "$cache_fingerprint" 2>&1 | tee ci-logs/cache.log; then
    echo 'WARNING: cache not restored; proceed with a cold build.'
  fi
}

case "${1:-}" in
  prepare)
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
    python3 build-system/Make/PostboxImportCheck.py . 2>&1 | tee ci-logs/postbox.log
    python3 Swiftgram/SGToolsCore/verify-local.py 2>&1 | tee ci-logs/preflight.log
    ;;
  native)
    configure_native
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
  compile)
    device_prepare
    configure_native
    # ios_framework applies the correct iOS transition; a bare Swift target may
    # otherwise compile for the host. No IPA or simulator boot in this mode.
    device_build --target=//Telegram:TelegramUIFramework 2>&1 | tee ci-logs/compile.log
    ;;
  ipa)
    [[ "${BUILD_CONFIG:-release_arm64}" == release_arm64 ]] || { echo 'QA IPA requires optimized release_arm64.' >&2; exit 1; }
    device_prepare
    # An early QA IPA does not require an additional simulator build. Full QA
    # can opt in to native XCTest; its failures remain fatal in the workflow.
    [[ -f build-system/ci-configuration.json ]] || configure_native
    device_build --outputBuildArtifactsPath=build/artifacts 2>&1 | tee ci-logs/build.log
    test -s build/artifacts/Swiftgram.ipa
    python3 ci/verify-ipa-icons.py build/artifacts/Swiftgram.ipa 2>&1 | tee ci-logs/icons.log
    python3 ci/report-ipa-size.py build/artifacts/Swiftgram.ipa 2>&1 | tee ci-logs/ipa-size.log
    if [[ -d build/artifacts/DSYMs && -n "$(ls -A build/artifacts/DSYMs)" ]]; then
      (cd build/artifacts && zip -qr Swiftgram.DSYMs.zip DSYMs)
    fi
    ls -lh build/artifacts/Swiftgram.ipa
    ;;
  *) echo 'Usage: prepare|core|native|compile|ipa' >&2; exit 2;;
esac
