# OpenMission for Windows — test build

For Windows 11 x64 with Docker Desktop using Linux containers, WSL 2 with Ubuntu,
and Ollama running on Windows. In Docker Desktop, enable integration for Ubuntu
under Settings → Resources → WSL Integration. Use `wsl -l -v` in PowerShell
to check that Ubuntu is using version 2. On a fresh PC, install Ubuntu with
`wsl --install -d Ubuntu` from an administrator PowerShell, restart when prompted,
and open Ubuntu once to create your Linux user. [WSL installation](https://learn.microsoft.com/en-us/windows/wsl/install) · [Docker Desktop WSL setup](https://docs.docker.com/desktop/features/wsl/) · [Ollama for Windows](https://docs.ollama.com/windows)

**MSI setup.** Run `OpenMission-Windows-x64.msi`. The launcher starts Docker Compose inside Ubuntu, shows image download progress, and opens Studio in your Windows browser. Projects are saved in `~/.local/share/openmission-windows/workspace` in Ubuntu. Open OpenMission from Start to return to Studio.

**ZIP setup.**

1. Extract the entire ZIP into a folder.
2. Open PowerShell in that folder and run:

   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Start-OpenMission.ps1
   ```

   The execution policy applies only to that process. No administrator prompt is
   required by the launcher. For a different WSL distribution, add
   `-Distribution "Ubuntu-24.04"`. Docker downloads the release images on the
   first start. OpenMission opens in your Windows browser after setup.
3. On first start, the launcher shows Windows RAM, dedicated GPU memory and suggested Thinking and Coding models. Press Enter to keep a suggestion or type an Ollama tag. Confirm the pair to download missing models and save it. If dedicated GPU memory is unknown or below the first usable tier, enter your own tags. Returning installations reuse their saved selections. In OM, use Utility to change them later. For the first
   compatibility test, build a small project, run its tests, launch the app,
   apply one Task, and confirm the launched app shows the change.

Startup checks both services' connection to Ollama and round-trips a file between
OM and an OM-launched container. If a check fails, keep the PowerShell output.
If Ollama works in Windows but fails in Docker, check host binding and Windows
Firewall for the Docker/WSL network. Avoid exposing port 11434 to public networks.

Finish active builds and tasks before stopping. Run the same command with
`-Stop` to stop the installation and preserve its data. Start it again to
confirm that your projects persist. For updates, stop the old package, extract
the new ZIP, and run its launcher using the same distribution and WSL user.

Files live under `~/.local/share/openmission-windows` in Ubuntu by default.
The launcher preserves settings, workspace, database and Hermes volume.
The deployment uses localhost ports from the shared release configuration.

Maintainers can build the ZIP from any deployment checkout with
`python3 windows/build-zip.py`. The Compose manifest, image version and bundled
service settings come from that checkout.
