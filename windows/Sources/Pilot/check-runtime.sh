#!/bin/sh
set -eu
dir=$(mktemp -d /workspace/.om-windows-check.XXXXXX)
trap 'rm -f "$dir/probe"; rmdir "$dir"' EXIT
printf 'api-wrote' > "$dir/probe"
docker run --rm --no-healthcheck --network none \
    --mount "type=bind,source=$OPENMISSION_HOST_WORKSPACE_ROOT/${dir##*/},target=/probe" \
    --entrypoint sh "$1" -ec 'test "$(cat /probe/probe)" = api-wrote && echo app-wrote > /probe/probe'
test "$(cat "$dir/probe")" = app-wrote
if [ -n "${2:-}" ]; then
    profile=$(mktemp /data/.hardware.XXXXXX)
    trap 'rm -f "$profile" "$dir/probe"; rmdir "$dir"' EXIT
    printf '%s' "$2" | base64 -d > "$profile"
    test -s "$profile"
    mv "$profile" /data/host-capabilities.json
fi
