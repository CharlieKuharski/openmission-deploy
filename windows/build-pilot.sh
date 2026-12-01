#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
out=${1:-"$repo/windows/build/pilot"}
mkdir -p "$out"
out=$(cd "$out" && pwd)
stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
cd "$stage"
tr -d '\r' < "$repo/.env.example" > release.env
cp "$repo/windows/Sources/Pilot/OpenMission.ico" .
# Compile only against the Windows .NET Framework contract. Mono's runtime
# assemblies expose extra overloads which compile locally but fail on Windows.
refs_package=Microsoft.NETFramework.ReferenceAssemblies.net48.1.0.3.nupkg
if [[ -n ${NET48_REFERENCE_PACKAGE:-} ]]; then
    cp "$NET48_REFERENCE_PACKAGE" "$refs_package"
else
    curl -fsSL --retry 2 "https://api.nuget.org/v3-flatcontainer/microsoft.netframework.referenceassemblies.net48/1.0.3/${refs_package,,}" -o "$refs_package"
fi
echo "8a7e348538e7eb91351696911689f49e3d4f63f8bab517432bbe159b8b1104a2  $refs_package" | sha256sum -c -
unzip -q "$refs_package" 'build/.NETFramework/v4.8/*.dll'
references=()
for name in mscorlib System System.Core System.Xml System.Xml.Linq System.Drawing System.Windows.Forms System.Management System.Web.Extensions Microsoft.CSharp; do
    references+=("-r:$stage/build/.NETFramework/v4.8/$name.dll")
done
cp "$repo/windows/Sources/Pilot/Installer.wxs" .
version=$(sed -n 's/.*<Product .* Version="\([0-9.]*\)".*/\1/p' Installer.wxs)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
printf '[assembly: System.Reflection.AssemblyFileVersion("%s.0")]\n' "$version" > Version.cs
mcs -noconfig -nostdlib "${references[@]}" -target:winexe -platform:x64 -optimize+ -out:OpenMission.exe -win32icon:OpenMission.ico Version.cs \
    -resource:release.env,release.env \
    "-resource:$repo/compose.yaml,compose.yaml" \
    "-resource:$repo/windows/Sources/Pilot/compose.native.yaml,compose.native.yaml" \
    "-resource:$repo/windows/Sources/Pilot/check-runtime.sh,check-runtime.sh" \
    "-resource:$repo/windows/Sources/compose.windows.yaml,compose.windows.yaml" \
    "-resource:$repo/windows/Sources/start-wsl.sh,start-wsl.sh" \
    "-resource:$repo/searxng/settings.yml,searxng/settings.yml" \
    "-resource:$repo/LICENSE,LICENSE" "-resource:$repo/NOTICE,NOTICE" \
    "$repo/windows/Sources/Pilot/Launcher.cs" "$repo/windows/Sources/Pilot/Prerequisites.cs" "$repo/windows/Sources/Pilot/WindowsRuntime.cs"
wixl -a x64 -o OpenMission-Windows-x64.msi Installer.wxs
# wixl leaves the file version empty even for a versioned executable.
msibuild OpenMission-Windows-x64.msi -q "UPDATE File SET Version='$version.0' WHERE File='LauncherFile'"
cp OpenMission.exe OpenMission-Windows-x64.msi "$out/"
