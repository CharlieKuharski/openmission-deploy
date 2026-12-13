"""Check both directions against disposable API data before advertising an upgrade."""
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time
from urllib.request import Request, urlopen


def number(version):
    if not re.fullmatch(r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)", version):
        raise ValueError(version)
    return tuple(map(int, version.split(".")))


def candidates(tags, minimum, target):
    return sorted({tag[1:] for tag in tags if re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", tag)
                   and number(minimum) <= number(tag[1:]) < number(target)}, key=number)


def verify(source, target, target_image):
    old = "charliekuharski/openmission:" + source
    with tempfile.TemporaryDirectory(prefix="om-upgrade-") as tmp:
        root = Path(tmp)
        for folder in ("data", "workspace"):
            (root / folder).mkdir()
        marker = root / "workspace" / "keep"
        marker.write_text("project files")
        recipe = root / "compose.yaml"
        recipe.write_text("""services:
  api:
    image: ${CHECK_IMAGE}
    user: "${CHECK_USER}"
    ports: ["127.0.0.1::8080"]
    volumes: ["./data:/data", "./workspace:/workspace"]
    environment:
      OPENMISSION_VERSION: "${CHECK_VERSION}"
      OPENMISSION_DB_PATH: /data/openmission.db
      OPENMISSION_API_ADDR: ":8080"
      OPENMISSION_REQUIRE_NONROOT: "false"
      HERMES_API_KEY: fixture
""")
        env = dict(os.environ, CHECK_USER=f"{os.getuid()}:{os.getgid()}", CHECK_IMAGE=old,
                   CHECK_VERSION=source)
        def compose(*args):
            return subprocess.check_output(["docker", "compose", "-p", root.name, "-f",
                                            str(recipe), *args], env=env, text=True, timeout=240).strip()

        def request(path, body=None):
            data = json.dumps(body).encode() if body else None
            with urlopen(Request(url + path, data, {"Content-Type": "application/json"}), timeout=5) as r:
                return json.load(r)

        try:
            for step, (version, image) in enumerate(((source, old), (target, target_image), (source, old))):
                env.update(CHECK_IMAGE=image, CHECK_VERSION=version)
                compose("up", "-d", "--wait", "--wait-timeout", "90")
                if len(compose("ps", "-q", "api").splitlines()) != 1:
                    raise RuntimeError("Expected one API")
                url = "http://" + compose("port", "api", "8080") + "/api/"
                for retry in range(20):
                    try:
                        health = request("health")
                        break
                    except OSError:
                        if retry == 19:
                            raise
                        time.sleep(1)
                if health.get("version") != version or health.get("status") != "ok":
                    raise RuntimeError(f"Unexpected health for {version}")
                if step < 2:
                    request("projects", {"name": f"Fixture{step}", "prompt": "Upgrade check"})
                for n in range(min(step, 1) + 1):
                    if request(f"projects/fixture{n}").get("id") != f"fixture{n}":
                        raise RuntimeError("Project did not survive version switch")
                if marker.read_text() != "project files":
                    raise RuntimeError("Workspace changed")
        finally:
            compose("down", "--timeout", "5")


def verified_sources(minimum, target, image):
    if minimum is None:
        return []
    tags = subprocess.check_output(["gh", "api", "--paginate", "repos/{owner}/{repo}/releases?per_page=100",
                                    "--jq", ".[] | select(.draft == false and .prerelease == false) | .tag_name"],
                                   text=True).splitlines()
    sources = candidates(tags, minimum, target)
    if not sources and number(minimum) < number(target):
        raise RuntimeError("No published source releases found")
    for source in sources:
        print(f"Checking {source} -> {target} -> {source}", flush=True)
        verify(source, target, image)
    return sources
