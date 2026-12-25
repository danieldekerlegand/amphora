#!/usr/bin/env bash
# Temporary. The same app three ways: unsigned as CI builds the example, signed ad hoc, and signed with the
# entitlements Xcode embeds for a simulator.
set -uo pipefail
cd "$(dirname "$0")"
source ../../packages/react-native/example/e2e/lib.sh
case $(uname -m) in
  arm64) start_tusd tusd_darwin_arm64 6d9ca29fee6a4280f628567e50efbb49a1c466cd7fa8fbd9dc4e7bd929fd9f5e ;;
  *)     start_tusd tusd_darwin_amd64 518dce46d9953d9fd9a5d786567eaaadf13ff2f1f5ad20c1e48f7204adf3fd9e ;;
esac
runtimes=$(xcrun simctl list runtimes | grep -oE 'iOS [0-9.]+ ' | sort -u); echo "$runtimes"
device=$(xcrun simctl list devices available | grep -m1 -oE 'iPhone 16 \([0-9A-F-]{36}\)' | grep -oE '[0-9A-F-]{36}')
xcrun simctl boot "$device"; xcrun simctl bootstatus "$device" | tail -1
for kind in unsigned signed entitled; do
  id=dev.amphora.probe.$kind; app="$work/$kind.app"; mkdir -p "$app"
  cat >"$app/Info.plist" <<P
<?xml version="1.0"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$id</string><key>CFBundleExecutable</key><string>probe</string><key>CFBundleName</key><string>probe</string>
<key>CFBundlePackageType</key><string>APPL</string><key>CFBundleVersion</key><string>1</string><key>CFBundleShortVersionString</key><string>1</string>
<key>MinimumOSVersion</key><string>17.0</string><key>UILaunchScreen</key><dict/>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/></dict></dict></plist>
P
  cat >"$work/ent.plist" <<P
<?xml version="1.0"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>application-identifier</key><string>FAKETEAMID.$id</string></dict></plist>
P
  link=(); [[ $kind == entitled ]] && link=(-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __entitlements -Xlinker "$work/ent.plist")
  xcrun --sdk iphonesimulator swiftc -target "$(uname -m)-apple-ios17.0-simulator" ${link[@]+"${link[@]}"} main.swift -o "$app/probe" || exit 1
  if [[ $kind == unsigned ]]; then codesign --remove-signature "$app/probe" || true; else codesign -s - -f "$app"; fi
  xcrun simctl install booted "$app"
  xcrun simctl spawn booted log stream --level debug --predicate 'process == "probe" OR process == "nsurlsessiond"' >"$work/$kind.log" & s=$!
  sleep 2; before=$(wc -l <"$work/tusd.log")
  xcrun simctl launch booted "$id"; sleep 34; kill $s
  echo "== $kind"; grep -o 'PROBE.*' "$work/$kind.log"
  tail -n +$((before+1)) "$work/tusd.log" | grep -oE 'method=[A-Z]+|status=[0-9]+' | sort | uniq -c
  grep nsurlsessiond "$work/$kind.log" | grep -iE ' (Error|Fault) |crash|exit' | cut -c1-300 | head -12
done
echo "== crash reports"
for f in $(ls -t ~/Library/Logs/DiagnosticReports/*nsurlsession* 2>/dev/null | head -2); do echo "$f"; head -c 9000 "$f"; done
