"""Build the Linux installer using only deploy-owned release files."""
import gzip
import io
import re
import tarfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
version = re.search(r"^OPENMISSION_VERSION=(\d+\.\d+\.\d+)$",
                    (root / ".env.example").read_text(), re.MULTILINE).group(1)
archive = root / "linux/build/OpenMission-Linux.tar.gz"
archive.parent.mkdir(exist_ok=True)
files = [".env.example", "README.md", "compose.yaml", "host-profile.sh",
         "model-policy.json", "openmission", "searxng/settings.yml"]
with archive.open("wb") as raw, gzip.GzipFile(filename="", fileobj=raw, mode="wb", mtime=0) as gz:
    with tarfile.open(fileobj=gz, mode="w", format=tarfile.USTAR_FORMAT) as tar:
        for name in files:
            data = (root / name).read_bytes()
            info = tarfile.TarInfo(f"openmission-{version}/{name}")
            info.size = len(data)
            info.mode = 0o755 if name in ("openmission", "host-profile.sh") else 0o644
            tar.addfile(info, io.BytesIO(data))
