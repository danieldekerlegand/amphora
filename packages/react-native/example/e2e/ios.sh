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
# As src/pick.ts would have left them: one that an upload names, one that none does, and one that is not the app's.
listed=$(uuidgen) unlisted=$(uuidgen)
mkdir -p "$documents/$listed" "$documents/$unlisted" "$documents/other"
cp "$work/source.bin" "$documents/$listed/source.bin"
xcrun simctl spawn booted log stream --level debug --predicate 'process == "AmphoraExample" OR (process == "nsurlsessiond" AND messageType == error)' >"$work/app.log" &
sleep 2
xcrun simctl launch booted $app -source "file://$documents/$listed/source.bin" -endpoint http://127.0.0.1:18091/files/

check_kept_files() {
  xcrun simctl launch --terminate-running-process booted $app >/dev/null
  for _ in $(seq 1 20); do [[ -d "$documents/$unlisted" ]] || break; sleep 1; done
  if [[ -d "$documents/$unlisted" ]]; then echo 'a file that no upload names was kept' >&2; return 1; fi
  if [[ ! -f "$documents/$listed/source.bin" || ! -d "$documents/other" ]]; then echo 'a file was deleted that is still wanted' >&2; return 1; fi
  echo 'only the file that no upload names was deleted'
  xcrun simctl launch --terminate-running-process booted $app -demo again >/dev/null
}

# Said at the end: the pictures are worth having either way, and a build takes half an hour.
# Joined by `&&`, because `set -e` does nothing to the left of one, not even in a subshell that sets it again.
verdict=0
wait_for_verdict && check_server && check_kept_files && check_next_sheet || verdict=1

# How it looks: the uploads above, then each screen with made-up ones.
if [[ -n "${SHOTS:-}" ]]; then
  mkdir -p "$SHOTS"
  for scheme in light dark; do
    xcrun simctl ui booted appearance "$scheme"
    for screen in live queue long details waiting failed done new loading empty; do
      if [[ $screen == live ]]; then extra=(); net=wifi; else extra=(-demo "$screen"); net=lte; fi
      xcrun simctl status_bar booted clear # or it keeps saying LTE
      xcrun simctl status_bar booted override --time 9:41 --batteryState charged --batteryLevel 100 --dataNetwork "$net" --cellularMode active --cellularBars 4
      xcrun simctl launch --terminate-running-process booted $app ${extra[@]+"${extra[@]}"} >/dev/null
      sleep 6
      xcrun simctl io booted screenshot "$SHOTS/ios-$screen-$scheme.png"
    done
  done
fi
exit $verdict
