# Sort

An open-source, native macOS file organizer that lives in the MacBook notch.
Drag files and folders to the notch and Google Gemini sorts them into the folders you choose.

**Configure once. Drag and drop forever.**

- Native Swift, SwiftUI and AppKit. No Electron, no backend, no account, no telemetry.
- Uses your own Gemini API key, stored in the macOS Keychain. Google bills Gemini usage to your account.
- Every move is validated locally, never overwrites a file, is recorded in a local history, and can be undone.
- Sorting by file type or date works without AI.

> Status: early development. Phase 0 (notch prototype) and Phase 1 (local organizer) are in progress.
> Google Drive upload is planned for the next phase.

## Requirements

- macOS 15 or later, on Apple silicon or Intel
- Swift 6 toolchain: Xcode, or just the Command Line Tools
- A Gemini API key from [Google AI Studio](https://aistudio.google.com/apikey), for AI sorting

## Build and run

```sh
scripts/test.sh            # run the test suite
scripts/build-app.sh       # build build/Sort.app (ad-hoc signed)
open build/Sort.app
```

- `scripts/run-dev.sh` builds a debug copy and launches it.
- Set `SORT_SUPPORT_DIR=/some/folder` to keep test data separate from your real history.
- With only the Command Line Tools installed, the scripts build against the macOS 26 SDK. The newest SDK's SwiftUI macros ship only with Xcode.
- Ad-hoc signed builds may ask for Keychain access again after each rebuild. That's expected.

## How it works

1. **Discover:** walks the dropped items without following symbolic links. It hashes contents and keeps repositories, app bundles and projects together.
2. **Understand:** reads text, PDFs, images (with on-device OCR), Office, iWork and archive listings locally.
3. **Classify:** sends short excerpts to Gemini, only with your consent, using schema-constrained JSON output. File contents are treated as untrusted data.
4. **Validate:** every proposed path is sanitized and confined to your destination. It also checks for conflicts, duplicates, permissions and free space.
5. **Organize:** moves with atomic no-overwrite renames. Each step is logged before it happens, so a crash can be reconciled and any batch can be undone.

Your data stays in `~/Library/Application Support/Sort` and your Keychain.

## License

MIT. See [LICENSE](LICENSE).
