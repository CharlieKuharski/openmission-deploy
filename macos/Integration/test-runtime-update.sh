#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$(mktemp -d /private/tmp/om-runtime-check-XXXXXXXX)
mkdir -p "$root/data" "$root/workspace"
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
project=$(basename "$root" | tr '[:upper:]' '[:lower:]')
cleanup() {
  docker compose -p "$project" -f "$root/original.yaml" down --remove-orphans >/dev/null || true
  rm -rf "$root"
}
trap cleanup EXIT
for version in 0.1.3 0.1.5; do
    api=$(docker image inspect "charliekuharski/openmission:$version" --format '{{index .RepoDigests 0}}')
    ui=$(docker image inspect "charliekuharski/openmission-ui:$version" --format '{{index .RepoDigests 0}}')
    file=original.yaml
    [[ $version == 0.1.3 ]] || file=next.yaml
    cat > "$root/$file" <<COMPOSE
services:
  api:
    image: $api
    environment:
      OPENMISSION_VERSION: "$version"
      OPENMISSION_DB_PATH: /data/openmission.db
      OPENMISSION_API_ADDR: ":8080"
      HERMES_API_KEY: integration-fixture
    volumes:
      - ./data:/data
      - ./workspace:/workspace
  ui:
    image: $ui
    ports:
      - "127.0.0.1:$port:8080"
    depends_on: [api]
COMPOSE
done
cp "$root/original.yaml" "$root/compose.yaml"
printf 'OPENMISSION_VERSION=0.1.3\nOPENMISSION_CHAT_MODEL=test-model\n' > "$root/.env"
docker compose -p "$project" -f "$root/compose.yaml" up -d --pull never --wait
api="http://localhost:$port/api"
curl -fsS --retry 10 --retry-all-errors "$api/health" | jq -e '.version=="0.1.3"'
curl -fsS -H 'Content-Type: application/json' -d '{"name":"Upgrade check","prompt":"A local test project"}' "$api/projects" >/dev/null
swiftc -swift-version 5 -parse-as-library -module-cache-path macos/build/module-cache macos/Sources/{Models,ModelPolicy,HostProfile,Deployment}.swift macos/UpdateService/RuntimeUpdater.swift macos/Integration/RuntimeUpdateCheck.swift -o "$root/check"
"$root/check" "$root" "$port"
curl -fsS "$api/projects/upgrade-check" | jq -e '.id=="upgrade-check"'
grep -Fx 'OPENMISSION_CHAT_MODEL=test-model' "$root/.env"
