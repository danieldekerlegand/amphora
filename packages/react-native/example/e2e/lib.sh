# Sourced by android.sh and ios.sh. Starts a pinned tusd and makes a file to upload.

work=$(mktemp -d)
tusd_pid=""
busy_pid=""
cleanup() {
  status=$?
  if [[ $status != 0 ]]; then tail -30 "$work/tusd.log" "$work/app.log" >&2 || true; fi
  [[ -n "$tusd_pid" ]] && kill "$tusd_pid" 2>/dev/null
  [[ -n "$busy_pid" ]] && kill "$busy_pid" 2>/dev/null
  rm -rf "$work"
  exit "$status"
}
trap cleanup EXIT

start_tusd() { # <name> <sha256>
  local archive="$1.zip"
  [[ $1 == *linux* ]] && archive="$1.tar.gz"
  curl -fsSL --retry 3 -o "$work/$archive" "https://github.com/tus/tusd/releases/download/v2.10.4/$archive"
  echo "$2  $work/$archive" | shasum -a 256 -c -
  if [[ $1 == *linux* ]]; then tar xzf "$work/$archive" -C "$work"; else unzip -q "$work/$archive" -d "$work"; fi
  mkdir "$work/data"
  "$work/$1/tusd" -host 0.0.0.0 -port 18091 -enable-experimental-protocol -upload-dir "$work/data" >"$work/tusd.log" 2>&1 &
  tusd_pid=$!
  for _ in $(seq 1 50); do curl -s -o /dev/null http://127.0.0.1:18091/files/ && break; sleep 0.1; done
  # For the end of an upload that nobody takes. src/e2e.ts asks it.
  python3 - >"$work/busy.log" 2>&1 <<'PY' &
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

class Busy(BaseHTTPRequestHandler):
    def answer(self):
        # Hung up on half way, a client may hear of a broken connection instead.
        left = int(self.headers.get("Content-Length") or 0)
        while left > 0 and (read := len(self.rfile.read(min(left, 1 << 20)))) > 0:
            left -= read
        self.send_response(503)
        self.send_header("Content-Length", "0")
        self.send_header("Connection", "close")
        self.end_headers()
    do_POST = do_PATCH = do_HEAD = do_DELETE = answer

ThreadingHTTPServer(("0.0.0.0", 18092), Busy).serve_forever()
PY
  busy_pid=$!
  dd if=/dev/urandom of="$work/source.bin" bs=1048576 count=60 2>/dev/null
}

wait_for_verdict() { # reads $work/app.log, which the caller fills
  for _ in $(seq 1 300); do
    if grep -q 'AMPHORA-E2E FAIL' "$work/app.log"; then grep 'AMPHORA-E2E' "$work/app.log" >&2; return 1; fi
    if grep -q 'AMPHORA-E2E PASS' "$work/app.log"; then grep -o 'AMPHORA-E2E PASS.*' "$work/app.log" | head -1; return 0; fi
    sleep 1
  done
  echo 'the app never reported' >&2
  return 1
}

# JavaScript's word is not enough: the bytes at rest decide.
check_server() {
  local info
  info=$(grep -l e2e.bin "$work/data/"*.info || true)
  for file in $info; do
    if cmp -s "${file%.info}" "$work/source.bin"; then echo 'the bytes at rest are identical to the source'; return 0; fi
  done
  echo "no upload on the server equals the source:" >&2
  ls -l "$work/data" >&2
  return 1
}
