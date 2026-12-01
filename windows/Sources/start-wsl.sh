#!/usr/bin/env bash
set -euo pipefail
umask 077

fail() { echo "OpenMission: $*" >&2; exit 1; }
bundle=$(cd "$(dirname "$0")" && pwd)
install=${XDG_DATA_HOME:-"$HOME/.local/share"}/openmission-windows
project=${COMPOSE_PROJECT_NAME:-openmission-windows}
action=${1:-start}
[[ $action == start || $action == stop ]] || fail 'Expected start or stop.'
docker_cli=${OPENMISSION_DOCKER_CLI:-docker}
command -v "$docker_cli" >/dev/null || fail "Cannot execute the Docker client: $docker_cli"
windows_cli=false
if [[ $docker_cli == *.exe ]]; then
    windows_cli=true
    # Windows executables inherit these installer variables through WSL interop.
    export WSLENV="${WSLENV:+$WSLENV:}OPENMISSION_DATA_ROOT/w:OPENMISSION_HOST_WORKSPACE_ROOT/w:COMPOSE_PROJECT_NAME/w:OM_DAEMON_WORKSPACE/w:OPENMISSION_VERSION/w:OPENMISSION_DOCKER_GID/w"
fi
host_path() {
    if $windows_cli; then wslpath -w "$1"; else printf '%s\n' "$1"; fi
}
client() { "$docker_cli" "$@"; }
# Windows CLI output can use CRLF even when read by Bash.
value() { client "$@" | tr -d '\r'; }
[[ $(value info --format '{{.OSType}}') == linux ]] || fail 'Start Docker Desktop using Linux containers.'
client compose version >/dev/null
mkdir -p "$install"
cd "$install"
if command -v flock >/dev/null; then
    exec 9>.launcher.lock
    flock -n 9 || fail 'Another launcher is already working on this installation.'
fi
compose_dir=$(host_path "$install")
compose() {
    client compose -p "$project" --project-directory "$compose_dir" --env-file "$compose_dir/.env" \
        -f "$compose_dir/compose.yaml" -f "$compose_dir/compose.windows.yaml" "$@"
}
# Host workspace and data belong to this installation, independent of the ZIP.
OPENMISSION_DATA_ROOT=$(host_path "$install/data")
OPENMISSION_HOST_WORKSPACE_ROOT=$(host_path "$install/workspace")
export OPENMISSION_DATA_ROOT OPENMISSION_HOST_WORKSPACE_ROOT
export COMPOSE_PROJECT_NAME="$project"
if [[ $action == stop ]]; then
    [[ -f compose.yaml ]] || fail 'No Windows installation here.'
    export OM_DAEMON_WORKSPACE="$install/workspace"
    compose stop
    exit
fi

version=$(sed -n 's/^OPENMISSION_VERSION=//p' "$bundle/release.env")
[[ -n $version ]] || fail 'The package is missing its release version.'
export OPENMISSION_VERSION="$version"
mkdir -p workspace data searxng
# Refuse to replace an active release. Starting the same healthy installation is safe.
active=$(value ps -q --filter "label=com.docker.compose.project=$project")
if [[ -n $active ]]; then
    for file in compose.yaml compose.windows.yaml searxng/settings.yml release.env; do
        cmp -s "$file" "$bundle/$file" || fail 'Stop the existing Windows installation before updating it.'
    done
else
    cp "$bundle/compose.yaml" "$bundle/compose.windows.yaml" "$bundle/release.env" .
    install -m 0644 "$bundle/searxng/settings.yml" searxng/settings.yml
fi
if [[ ! -f .env ]]; then
    command -v openssl >/dev/null || fail 'Install openssl in Ubuntu for first-time setup.'
    envtmp=$(mktemp .env.XXXXXX)
    for key in HERMES_API_KEY BROWSERLESS_TOKEN HERMES_DASHBOARD_BASIC_AUTH_PASSWORD; do
        secret=$(openssl rand -hex 32)
        printf '%s=%s\n' "$key" "$secret" >> "$envtmp"
    done
    sed -E '/^(HERMES_API_KEY|BROWSERLESS_TOKEN|HERMES_DASHBOARD_BASIC_AUTH_PASSWORD)=/d' release.env >> "$envtmp"
    mv "$envtmp" .env
elif [[ -z $active && $(sed -n 's/^OPENMISSION_VERSION=//p' .env) != "$version" ]]; then
    envtmp=$(mktemp .env.XXXXXX)
    sed '/^OPENMISSION_VERSION=/d' .env > "$envtmp"
    printf '\nOPENMISSION_VERSION=%s\n' "$version" >> "$envtmp"
    mv "$envtmp" .env
fi

export OM_DAEMON_WORKSPACE="$install/workspace"
image=$(compose config --format json | python3 -c 'import json, sys; print(json.load(sys.stdin)["services"]["api"]["image"])')
# The graphical installer consumes one line per image. Keep the ZIP launcher quiet.
if [[ -z $active && ${OPENMISSION_SHOW_IMAGE_PROGRESS:-0} == 1 ]]; then
    refs=$(compose config --images | tr -d '\r' | sort -u)
    [[ -n $refs ]] || fail 'Compose did not specify any runtime images.'
    mapfile -t images <<< "$refs"
    for i in "${!images[@]}"; do
        ref=${images[i]}
        printf 'OM_IMAGES %d %d %s\n' "$i" "${#images[@]}" "$ref"
        if ! client image inspect --format '{{.Id}}' "$ref" >/dev/null 2>&1; then
            client pull --quiet "$ref"
        fi
    done
    printf 'OM_IMAGES %d %d -\n' "${#images[@]}" "${#images[@]}"
fi
# Keep the WSL bind alive while starting the services that will retain it.
holder=$(value run --rm -d --no-healthcheck \
    --mount "type=bind,src=$OPENMISSION_HOST_WORKSPACE_ROOT,dst=/workspace" \
    --mount type=bind,src=/var/run/docker.sock,dst=/var/run/docker.sock \
    --entrypoint sleep "$image" 1800)
trap 'client rm -f "$holder" >/dev/null 2>&1 || true' EXIT
OM_DAEMON_WORKSPACE=$(value inspect --format '{{range .Mounts}}{{if eq .Destination "/workspace"}}{{.Source}}{{end}}{{end}}' "$holder")
[[ $OM_DAEMON_WORKSPACE == /* ]] || fail 'Docker returned no absolute workspace mount source.'
OPENMISSION_DOCKER_GID=$(value exec "$holder" stat -c '%g' /var/run/docker.sock)
export OPENMISSION_DOCKER_GID

if [[ -z $active && ! -f .storage-prepared ]]; then
    compose run --rm --no-deps --user 0 api /app/openmission-api prepare-runtime
    touch .storage-prepared
fi
if [[ -z $active ]]; then
    compose up -d --wait --wait-timeout 240
else
    # Never recreate an active API or cancel a build on a repeated launch.
    [[ $(compose ps --status running -q api) ]] || fail 'Partial installation. Stop it and start again.'
    running=$(compose ps -q api | tr -d '\r')
    [[ $(value inspect --format '{{.Config.Image}}' "$running") == "$image" ]] || fail 'Stop the active release before changing its version.'
fi
compose exec -T api wget -q -T 10 -O /dev/null http://host.docker.internal:11434/api/tags ||
    fail 'API cannot reach Windows Ollama at host.docker.internal:11434. Check Ollama and Docker Desktop networking.'
compose exec -T --user hermes hermes-gateway docker version --format '{{.Server.Version}}' >/dev/null ||
    fail 'Hermes cannot access the Docker engine.'
compose exec -T --user hermes hermes-gateway /opt/hermes/.venv/bin/python -c \
    'import urllib.request; urllib.request.urlopen("http://host.docker.internal:11434/api/tags", timeout=10).close()' ||
    fail 'Hermes cannot reach Windows Ollama.'
compose exec -T api sh -eu -s -- "$image" <<'CHECK' || fail 'Generated containers cannot share the API workspace.'
dir=$(mktemp -d /workspace/.om-windows-check.XXXXXX)
trap 'rm -f "$dir/probe"; rmdir "$dir"' EXIT
printf 'api-wrote' > "$dir/probe"
docker run --rm --no-healthcheck --network none \
    --mount "type=bind,source=$OPENMISSION_HOST_WORKSPACE_ROOT/${dir##*/},target=/probe" \
    --entrypoint sh "$1" -ec 'test "$(cat /probe/probe)" = api-wrote && echo app-wrote > /probe/probe'
test "$(cat "$dir/probe")" = app-wrote
CHECK
if [[ -n ${2:-} ]]; then
    compose exec -T api sh -eus -- "$2" <<'REPORT' || echo "Warning: could not save the hardware profile." >&2
file=$(mktemp /data/.hardware.XXXXXX)
trap 'rm -f "$file"' EXIT
printf '%s' "$1" | base64 -d > "$file"
test -s "$file"
mv "$file" /data/host-capabilities.json
REPORT
fi
port=$(compose port ui 8080 | tr -d '\r')
# The MSI also tests this Windows-published URL from the Windows launcher.
if ! $windows_cli; then
    curl --fail --silent --show-error --max-time 10 "http://$port/api/health" >/dev/null
fi
echo "OpenMission $version is ready at http://$port"
