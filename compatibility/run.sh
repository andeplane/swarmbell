#!/usr/bin/env bash
set -euo pipefail
dir="$(cd "$(dirname "$0")" && pwd)"
out="${1:?Pass a new directory for synthetic captures}"
mkdir -p "$(dirname "$out")"
if [[ -e "$out" ]]; then echo "Please provide a new output directory." >&2; exit 2; fi
staging="$(mktemp -d "$(dirname "$out")/.swarmbell-compat.XXXXXXXX")"
image="swarmbell-compat:$(date +%s)-$$"
container=
cleanup() {
  if [[ -n "$container" ]]; then docker rm -f "$container" >/dev/null; fi
  docker image rm "$image" >/dev/null || true
}
trap cleanup EXIT
if [[ "${SWARMBELL_REUSE_PROBE_CACHE:-}" == 1 ]]; then
  docker build --tag "$image" "$dir"
else
  docker build --pull --no-cache --tag "$image" "$dir"
fi
container=$(docker create --network none --cap-drop ALL --security-opt no-new-privileges \
  --pids-limit 384 --memory 3g "$image")
# Copy out only generated files. No source checkout or host directory is mounted.
status=0
docker start --attach "$container" || status=$?
docker cp "$container:/results/." "$staging/"
if [[ -n "$(find "$staging" ! -type d ! -type f -print -quit)" ]]; then
  echo "Unexpected non-regular file in the probe output" >&2
  exit 1
fi
mv "$staging" "$out"
[[ "$(docker inspect --format '{{.State.ExitCode}}' "$container")" == 0 ]] || exit 1
exit "$status"
