# Mac runtime releases

The launcher compares the latest published installer release with the version served by its own Compose project. The first launcher and API with updater support must be installed together. For a release requiring a new launcher, leave `rollbackCompatibleFrom` empty. For a runtime-only release, list the exact previous runtime versions tested for upgrade **and rollback**, including persisted database compatibility. An empty list makes Studio offer the DMG.

The tag workflow generates `mac-runtime.json` from the tagged Compose file and public image digests and includes it in SHA256SUMS. Only the Mac launcher supplies the updater opt-in when starting its stack.

For the local Compose switch and recovery test, pull the Apple Silicon API and UI images for versions 0.1.3 and 0.1.5 and run `bash macos/Integration/test-runtime-update.sh`. It uses disposable data, a temporary port and a fixture release feed. Also test a real approved release pair before listing it in the compatibility file.
