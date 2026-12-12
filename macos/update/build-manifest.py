"""Publish a runtime-only Compose recipe from the exact tagged installer source."""
import hashlib
from compatibility import verified_sources
import json
from pathlib import Path
import re
import subprocess
import sys

root = Path(__file__).resolve().parents[2]
tag, output = sys.argv[1:]
assert re.fullmatch(r"v\d+\.\d+\.\d+", tag)
version = tag[1:]
policy = json.loads((root / "macos/update/compatibility.json").read_text())
refs = []


def pin(match):
    ref = match[1].replace("${DOCKERHUB_NAMESPACE:-charliekuharski}", "charliekuharski").replace(
        "${OPENMISSION_VERSION:?OPENMISSION_VERSION is required}", version)
    if "@sha256:" not in ref:
        digest = subprocess.check_output(["docker", "buildx", "imagetools", "inspect", ref,
                                          "--format", "{{.Manifest.Digest}}"], text=True).strip()
        ref += "@" + digest
    if not re.fullmatch(r"[a-z0-9./:_-]+@sha256:[a-f0-9]{64}", ref):
        raise ValueError("Invalid release image " + ref)
    refs.append(ref)
    return "    image: " + ref


compose = re.sub(r"^    image: (.+)$", pin, (root / "compose.yaml").read_text(), flags=re.M)
if not refs or len(refs) != len(re.findall(r"^ +image:", compose, flags=re.M)):
    raise ValueError("Every Compose image must have a pinned release reference")
api = next(ref for ref in refs if ref.startswith("charliekuharski/openmission:"))
policy["rollbackCompatibleFrom"] = verified_sources(policy.pop("minimumRuntime"), version, api)
Path(output).write_text(json.dumps(dict(policy, version=version, compose=compose, images=refs,
                                        sha256=hashlib.sha256(compose.encode()).hexdigest())))
