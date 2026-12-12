# Mac runtime releases

The installer workflow builds mac-runtime.json from the tagged Compose recipe and pinned image digests. It enumerates published stable releases from minimumRuntime through the last release before the target. GitHub drafts, prereleases and installer-only revisions are excluded.

Each source API creates a disposable project. The target API must read it and create another project. The original API must reopen both after rollback. Each switch checks the reported version, workspace marker and single running API. Any failure stops publication. The manifest retains the exact rollbackCompatibleFrom list for existing managers. These checks exercise API persistence. The manager also checks the actual installation's storage, ports and protocol before replacement.

Keep minimumRuntime unchanged for ordinary releases. Raise it only for an incompatible migration after establishing the required upgrade path. Set it to null when a new launcher is required.

Run python3 -B -m unittest discover -s macos/update from the repository root. For forced recovery run scripts/test-update-manager.sh in the runtime repository with the 0.1.3 and 0.1.9 API images pulled.
