#!/usr/bin/env bash
# Build the platform downloads using the policy exported by the matching OM release.
set -euo pipefail
cd "$(dirname "$0")"
version() { sed -n 's/^OPENMISSION_VERSION=//p' "$1"; }
release=$(version .env.example)
scratch=$(mktemp -d)
mounted=false
cleanup() {
    if [[ $mounted == true ]]; then hdiutil detach "$scratch/dmg" >/dev/null || return; fi
    rm -rf "$scratch"
}
trap cleanup EXIT
namespace=${OM_VERIFY_IMAGE_NAMESPACE:-$(sed -n 's/^DOCKERHUB_NAMESPACE=//p' .env.example)}
image="${namespace:?missing image namespace}/openmission:$release"
docker run --rm --network none --entrypoint cat "$image" /app/model-policy.json > "$scratch/api-policy.json"
cmp model-policy.json "$scratch/api-policy.json"
python3 windows/build-zip.py
"${OM_PWSH:-pwsh}" -NoProfile -File windows/Tests/test-launcher.ps1
bash macos/test.sh
bash macos/build-dmg.sh
zip=windows/build/OpenMission-Windows-x64.zip
unzip -p "$zip" model-policy.json > "$scratch/zip-policy.json"
unzip -p "$zip" release.env > "$scratch/zip.env"
mkdir "$scratch/dmg"
hdiutil attach -readonly -nobrowse -mountpoint "$scratch/dmg" macos/build/OpenMission.dmg >/dev/null
mounted=true
res="$scratch/dmg/OpenMission.app/Contents/Resources"
cmp host-profile.sh "$res/host-profile.sh"
for policy in "$scratch/zip-policy.json" "$res/model-policy.json"; do cmp "$scratch/api-policy.json" "$policy"; done
for envfile in "$scratch/zip.env" "$res/release.env"; do
    cmp .env.example "$envfile"
done
python3 linux/build-tar.py
mkdir -p release-build
cp linux/build/OpenMission-Linux.tar.gz macos/build/OpenMission.dmg windows/build/OpenMission-Windows-x64.zip release-build/
(cd release-build && shasum -a 256 OpenMission.dmg OpenMission-Windows-x64.zip OpenMission-Linux.tar.gz > SHA256SUMS)
printf 'Verified OM %s, API %s, both installers, policy SHA-256 ' "$release" "$image"
shasum -a 256 model-policy.json | cut -d ' ' -f 1
