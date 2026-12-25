#!/usr/bin/env bash
set -euo pipefail

# Whether every image this directory pins can still be pulled. A registry may drop a digest no tag points at any more,
# and until then nothing says so: every run that has it cached stays green.

compose=${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/docker-compose.yml}
images=$(sed -nE 's/^[[:space:]]*image:[[:space:]]*([^[:space:]#]+).*/\1/p' "$compose")
[[ -n "$images" ]] || { echo "no images in $compose" >&2; exit 1; }

failed=0
while read -r image; do
  if [[ ! "$image" =~ @sha256:[0-9a-f]{64}$ ]]; then
    echo "NOT PINNED  $image" >&2; failed=1
  elif answer=$(docker buildx imagetools inspect "$image" 2>&1); then
    echo "resolves    $image"
  else
    echo "GONE        $image" >&2; sed 's/^/            /' <<<"$answer" >&2; failed=1
  fi
done <<<"$images"
exit $failed
