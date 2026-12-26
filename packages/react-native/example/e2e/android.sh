#!/usr/bin/env bash
set -euo pipefail

# The React Native module on a running emulator or device, against a real tusd. Expects the debug app to be
# built with its JavaScript inside: ./gradlew :app:assembleDebug -PbundleInDebug

example=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=packages/react-native/example/e2e/lib.sh
source "$example/e2e/lib.sh"
app=dev.amphora.example

start_tusd tusd_linux_amd64 a55e2b9070eb360cbff39dd874090c56ba978126bff39e603e8604a9c916bff0
adb install -r "$example/android/app/build/outputs/apk/debug/app-debug.apk"
adb push "$work/source.bin" /data/local/tmp/source.bin
adb shell "run-as $app mkdir -p files && run-as $app cp /data/local/tmp/source.bin files/source.bin"
adb logcat -c
adb logcat '*:E' ReactNativeJS:V Amphora:V >"$work/app.log" &
# 10.0.2.2 is the machine the emulator runs on.
adb shell am start -W -n "$app/.MainActivity" \
  --es source "file:///data/user/0/$app/files/source.bin" --es endpoint http://10.0.2.2:18091/files/
wait_for_verdict
check_server
adb shell am start -S -W -n "$app/.MainActivity" --es demo again >/dev/null
check_next_sheet

# How it looks: the uploads above, then each screen with made-up ones.
if [[ -n "${SHOTS:-}" ]]; then
  mkdir -p "$SHOTS"
  adb shell settings put global sysui_demo_allowed 1
  for command in 'clock -e hhmm 0941' 'notifications -e visible false' 'battery -e level 100 -e plugged false'; do
    adb shell "am broadcast -a com.android.systemui.demo -e command $command" >/dev/null
  done
  for scheme in light dark; do
    adb shell cmd uimode night "$([[ $scheme == dark ]] && echo yes || echo no)" >/dev/null
    for screen in live queue long details waiting failed done new loading empty; do
      if [[ $screen == live ]]; then extra=(); net='wifi show -e mobile hide'; else extra=(--es demo "$screen"); net='wifi hide -e mobile show -e datatype lte'; fi
      adb shell "am broadcast -a com.android.systemui.demo -e command network -e $net -e level 4 -e fully true" >/dev/null
      adb shell am start -S -W -n "$app/.MainActivity" "${extra[@]}" >/dev/null
      sleep 6
      adb exec-out screencap -p >"$SHOTS/android-$screen-$scheme.png"
    done
  done
fi
