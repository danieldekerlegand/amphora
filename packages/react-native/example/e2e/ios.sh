#!/usr/bin/env bash
set -euo pipefail

# The React Native module on a booted simulator, against a real tusd. Expects the app at $1, a Debug build made
# with FORCE_BUNDLING=1 so that its JavaScript is inside.

example=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=packages/react-native/example/e2e/lib.sh
source "$example/e2e/lib.sh"
app=dev.amphora.example

case $(uname -m) in
  arm64) start_tusd tusd_darwin_arm64 6d9ca29fee6a4280f628567e50efbb49a1c466cd7fa8fbd9dc4e7bd929fd9f5e ;;
  *)     start_tusd tusd_darwin_amd64 518dce46d9953d9fd9a5d786567eaaadf13ff2f1f5ad20c1e48f7204adf3fd9e ;;
esac
xcrun simctl install booted "$1"
documents="$(xcrun simctl get_app_container booted $app data)/Documents"
mkdir -p "$documents"
cp "$work/source.bin" "$documents/source.bin"
xcrun simctl spawn booted log stream --level debug --predicate 'process == "AmphoraExample" OR (process == "nsurlsessiond" AND messageType == error)' >"$work/app.log" &
sleep 2
xcrun simctl launch booted $app -source "file://$documents/source.bin" -endpoint http://127.0.0.1:18091/files/
# Said at the end: the pictures are worth having either way, and a build takes half an hour.
set +e
(set -e; wait_for_verdict; check_server)
verdict=$?
set -e

# How it looks: the uploads above, then each screen with made-up ones.
if [[ -n "${SHOTS:-}" ]]; then
  mkdir -p "$SHOTS"
  xcrun simctl status_bar booted override --time 9:41 --batteryState charged --batteryLevel 100
  for scheme in light dark; do
    xcrun simctl ui booted appearance "$scheme"
    for screen in live queue long details waiting failed done new loading empty; do
      if [[ $screen == live ]]; then extra=(); net=wifi; else extra=(-demo "$screen"); net=lte; fi
      xcrun simctl status_bar booted override --dataNetwork "$net" --cellularMode active --cellularBars 4
      xcrun simctl launch --terminate-running-process booted $app ${extra[@]+"${extra[@]}"} >/dev/null
      sleep 6
      xcrun simctl io booted screenshot "$SHOTS/ios-$screen-$scheme.png"
    done
  done
fi
exit $verdict
