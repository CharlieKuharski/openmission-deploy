"""Package Windows setup from the same release inputs used by the Mac DMG."""
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile

windows = Path(__file__).resolve().parent
repo = windows.parent
output = windows / "build" / "OpenMission-Windows-x64.zip"
output.parent.mkdir(exist_ok=True)
with ZipFile(output, "w", ZIP_DEFLATED) as archive:
    for name in ("Start-OpenMission.ps1", "ModelSetup.ps1", "start-wsl.sh", "compose.windows.yaml"):
        archive.write(windows / "Sources" / name, name)
    archive.write(windows / "README.md", "README.md")
    for name in ("model-policy.json", "compose.yaml", ".env.example", "searxng/settings.yml", "LICENSE", "NOTICE"):
        if name == ".env.example":
            # Bash reads the release tag in WSL, including for ZIPs built from
            # Windows checkouts that use CRLF.
            archive.writestr("release.env", (repo / name).read_bytes().replace(b"\r\n", b"\n"))
        else:
            archive.write(repo / name, name)
print(output)
