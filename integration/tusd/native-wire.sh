#!/usr/bin/env bash
set -euo pipefail

# The iOS 17+ path against a real tusd: URLSession creates the upload and resumes it.
#
# swift-wire.sh speaks tus 1.0 through the control plane. This runs the production engine, registry and
# NativeResumableTransport, interrupts an upload twice in two different ways, and compares the bytes tusd
# holds with the source. Needs a Mac, because only Apple's URLSession speaks the draft; elsewhere it
# exits 77, which is a skip and not a pass (see lib.sh). tusd is a pinned release binary, since CI's
# macOS runners have no Docker.

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
# shellcheck source=integration/tusd/lib.sh
source "$root/integration/tusd/lib.sh"
[[ $(uname -s) == Darwin ]] || amphora_skip 'only macOS has the URLSession this exercises'
amphora_require_commands curl swift shasum unzip

version=v2.10.4
case $(uname -m) in
  arm64) name=tusd_darwin_arm64; sha=6d9ca29fee6a4280f628567e50efbb49a1c466cd7fa8fbd9dc4e7bd929fd9f5e ;;
  *)     name=tusd_darwin_amd64; sha=518dce46d9953d9fd9a5d786567eaaadf13ff2f1f5ad20c1e48f7204adf3fd9e ;;
esac

work=$(mktemp -d)
tusd_pid=""
sampler=""
cleanup() {
  status=$?
  [[ $status == 0 ]] || tail -40 "$work/tusd.log" >&2 || true
  [[ -n "$tusd_pid" ]] && kill "$tusd_pid" 2>/dev/null
  [[ -n "$sampler" ]] && kill "$sampler" 2>/dev/null
  rm -rf "$work"
}
trap cleanup EXIT

curl -fsSL --retry 3 -o "$work/tusd.zip" "https://github.com/tus/tusd/releases/download/$version/$name.zip"
echo "$sha  $work/tusd.zip" | shasum -a 256 -c -
unzip -q "$work/tusd.zip" -d "$work"
mkdir "$work/data"
"$work/$name/tusd" -host 127.0.0.1 -port 18090 -enable-experimental-protocol -upload-dir "$work/data" \
  >"$work/tusd.log" 2>&1 &
tusd_pid=$!
endpoint=http://127.0.0.1:18090/files/
for _ in $(seq 1 50); do curl -s -o /dev/null "$endpoint" && break; sleep 0.1; done

swift build --package-path "$root/ios" --product AmphoraTusdIntegration
binary="$(swift build --package-path "$root/ios" --show-bin-path)/AmphoraTusdIntegration"

# Large enough that an interruption lands in the middle; the phases fail if it does not.
source_file="$work/source.bin"
dd if=/dev/urandom of="$source_file" bs=1048576 count=600 2>/dev/null
staging="$HOME/Library/Application Support/Amphora/Staging"

stored_matches() {
  local stored
  stored=$(find "$work/data" -type f ! -name '*.info' ! -name '*.lock')
  [[ $(printf '%s\n' "$stored" | wc -l) -eq 1 ]] || { echo "expected one upload, found: $stored" >&2; exit 1; }
  cmp "$stored" "$source_file"
  [[ ! -s "$work/staged" ]] || { echo "I6: files were staged on the way:" >&2; sort -u "$work/staged" >&2; exit 1; }
  grep -q 'Ünïcode name.bin' "$stored.info" || { echo "tusd was not told the file name" >&2; cat "$stored.info" >&2; exit 1; }
  rm -rf "${work:?}/data/"*
  echo "$1: the bytes at rest are identical to the source"
}

# I6 asks about the whole run, not only its end.
mkdir -p "$staging"
( while :; do find "$staging" -type f 2>/dev/null || true; sleep 0.05; done >"$work/staged" ) &
sampler=$!

"$binary" native-pause "$endpoint" "$source_file" "$work/pause.db"
stored_matches 'paused and resumed'

dies_and_relaunches() { # <path>
  set +e
  "$binary" "$1-die" "$endpoint" "$source_file" "$work/$1.db"
  status=$?
  set -e
  [[ $status == 137 ]] || { echo "$1-die exited $status; expected 137 (SIGKILL)" >&2; exit 1; }
  "$binary" "$1-relaunch" "$endpoint" "$source_file" "$work/$1.db"
}
dies_and_relaunches native
stored_matches 'killed and relaunched'

# The path below iOS 17. A background session there can only send a whole file, so it is allowed the remainder of an
# interrupted upload as one.
kill "$sampler" || { echo "nobody watched for staged files" >&2; exit 1; }
wait "$sampler" 2>/dev/null || true; sampler=""
: >"$work/staged"
dies_and_relaunches tus10
stored_matches 'below iOS 17, killed and relaunched'
[[ -z $(find "$staging" -type f 2>/dev/null) ]] || { echo "a remainder was left behind" >&2; exit 1; }

# And tus 1.0 itself, one request at a time, with the disk measured.
TUSD_DATA="$work/data" TUSD_ENDPOINT="$endpoint" "$root/integration/tusd/swift-wire.sh"
