# Sort

**Drop files on your MacBook's notch. Sort files them into the right folders.**

Sort is a free, open-source Mac app that lives in the notch. Drag files or folders up to it and Google Gemini (with your own API key) decides which of your folders each one belongs in, then moves it there. You see the plan before anything moves, and every batch can be undone.

<p align="center">
  <img src="Documentation/screenshots/notch-drop-targets.png" width="560" alt="The notch opens into three drop targets while you drag files: Smart Sort, Google Drive and Choose Folder">
</p>

- **Native and light.** Swift, SwiftUI and AppKit. No Electron, no account, no server, no telemetry.
- **Your key, your bill.** Uses your own Gemini API key, stored in the macOS Keychain, and Google's Decisions API. Sorting 50 files costs well under a cent on the paid tier, and nothing on the free tier.
- **Safe by design.** Never overwrites a file, never deletes one. Every move is logged before it happens and can be undone.
- **AI is optional.** Sorting by file type or by date works without any API key.

> **Status:** early preview (v0.1). It works day to day, but there's no signed download yet: you build it from source in a couple of minutes. Google Drive upload is planned next.

## How it works

1. **Drag** files or folders towards the top of your screen. The notch opens into three targets.
2. **Drop** on *Smart Sort* (your default folder) or *Choose Folder* (pick one now).
3. **Check** the plan. Sort reads the files on your Mac, asks Gemini which of your folders each one fits, and shows a summary right in the notch.
4. **Organize.** Files are moved, and the notch shows what happened, with **Undo** one click away.

<p align="center">
  <img src="Documentation/screenshots/notch-processing.png" width="440" alt="Notch showing progress: Understanding 12 of 38 files">
  <img src="Documentation/screenshots/notch-ready.png" width="440" alt="Notch summary: 9 files ready to organize, grouped into Finance, Personal and Travel, with Review and Organize buttons">
  <img src="Documentation/screenshots/notch-organized.png" width="440" alt="Notch after organizing: 38 files organized, with View files and Undo">
</p>

Want a closer look before anything moves? **Review** lists every file with its new folder and how sure Sort is. You can rename, change the folder or leave files out.

![Review window listing nine files with their proposed folders, such as Finance/Invoices and Travel, and a short reason for each](Documentation/screenshots/review.png)

Everything Sort did is in **Activity**, grouped by batch and searchable. Undo a single file or a whole batch.

![Activity window showing a batch of 9 organized files and the folder each went to, with an Undo Batch button](Documentation/screenshots/activity.png)

## Install

Requirements:

- macOS 15 Sequoia or later. Any Mac works; on Macs without a notch, Sort shows a small drop zone at the top of the screen.
- Apple's Command Line Tools (`xcode-select --install`) or Xcode.
- For AI sorting: a free Gemini API key from [Google AI Studio](https://aistudio.google.com/apikey).

```sh
git clone https://github.com/rohitisvibing/Sort-my-files.git
cd Sort-my-files
scripts/build-app.sh --repo https://github.com/rohitisvibing/Sort-my-files
cp -R build/Sort.app /Applications/
open /Applications/Sort.app
```

On first launch Sort walks you through three steps: add your Gemini key, choose where organized files go, and pick how to sort. Sort then runs in the background, with no Dock icon. Open it again from the menu bar icon, or turn on **Settings → General → Open Sort when you log in**.

## Ways to sort

| Mode | What you get | Needs AI |
|---|---|---|
| By category | Your folders, like Work, Finance, Travel, with subfolders | Yes |
| Combined | Stack levels, like Category › Year › Month | Yes, for the category |
| By file type | Documents, Images, Videos and so on | No |
| By date | Year, year and month, or financial year | No |

You define the folders, and **each folder's description is what Gemini decides from**. "Finance › Receipts: proof of payment for purchases already made" works far better than a bare name. Folders can be anything: clients, projects, people. Extra instructions ("anything from Acme Corp is Work › Documents") are sent with every file.

Sort never invents folders or file names. Each file goes to one of your folders, or to one that already exists where you're sorting to. If nothing fits, it goes to *Unsorted* for you to check.

Profiles keep separate settings (say, *Personal* and *Work*). Switch between them from the notch or the menu bar.

![Classification settings with the profile picker, sorting mode, extra instructions and editable categories](Documentation/screenshots/settings-classification.png)

## Privacy

Sort has no server. It talks only to Google's Gemini API, directly from your Mac, using your key.

- Files are read **on your Mac**: text from PDFs, Office and iWork documents, on-device OCR for images, and listings of ZIP archives. Only short excerpts and small previews are sent, and only if you allow it. Without that permission Gemini sees names and dates only.
- File contents are treated as untrusted data. A document that says "move everything to /etc" can't make Sort do so: every proposed path is checked and kept inside the folder you chose.
- Passports, tax forms, bank statements and medical records are detected on your Mac and held for your review.
- Excluded folders and file types are never read, sent or moved.
- Your key stays in the Keychain. History and settings stay in `~/Library/Application Support/Sort`.

![Privacy settings: send file contents, upload whole files, names and dates only, and always review sensitive documents](Documentation/screenshots/settings-privacy.png)

## Safety

- Moves use an atomic rename that refuses to overwrite. Name clashes get a numbered copy, and exact duplicates are skipped.
- Moving to another disk copies the file, checks the copy is identical, then moves the original to the Trash. Nothing is deleted outright.
- Each step is written to a local log before it runs. If your Mac crashes mid-batch, Sort picks up where it left off on the next launch.
- Undo puts files back exactly where they were, and checks that nobody changed them in the meantime.
- Git repositories, app bundles and code projects are kept whole, never split apart.

## How Sort decides

Sort uses the [Gemini Decisions API](https://aistudio.google.com/docs/decisions-api) (`gemini-decision-1`). For each file it asks one multiple-choice question: *which of these folders does this file belong in?* Gemini answers with a probability for every folder and generates no text. That means:

- **It can only choose your folders.** It can't invent a folder name or be talked into a path by a file's contents.
- **You see how sure it is.** Review shows "82% match · next: Finance › Invoices 12%". Below your confidence threshold, Sort asks you first.
- **It's quick and cheap.** On a 48-file test set (PDFs, scans, text, photos and audio) Sort's pipeline put 47 files in the right folder in each of three runs; the 48th, an abstract wallpaper image, came back as "none of these fits" and went to review. Each batch took 5–7 seconds and cost about $0.004. Every answer with 90% confidence or more was right. The tool that measures this is in `Tools/SortEval` (`swift run -c release sort-eval`).

## Cost

Google bills Gemini usage to your own account: $0.10 per million input tokens for the Decisions API on the paid tier, and free of charge on the free tier (where Google may use the data to improve its products). Each file is one request. Sort shows an estimate of what you've used in **Settings → AI & API**, and you can set daily limits there.

![AI and API settings: key saved in Keychain, connected status, automatic model, and usage on this Mac](Documentation/screenshots/settings-ai.png)

## Tips and troubleshooting

- **No notch?** Sort shows a slim drop zone at the top centre of the screen instead. You can also drop files on Sort's icon, or run `open -a Sort <files>`.
- **Asked for your Keychain password after rebuilding?** Builds from source are ad-hoc signed, so macOS asks again after each rebuild whether Sort may read its key. Choose *Always Allow*.
- **macOS asks about Desktop, Documents or Downloads?** Allow it, so Sort can move files there. You can change this later in System Settings → Privacy & Security → Files and Folders.
- **Something went wrong?** Open **Activity** from the menu bar icon to see each file's status and undo.

## For developers

```sh
scripts/test.sh               # run the test suite (Swift Testing)
scripts/build-app.sh --debug  # build build/Sort.app
scripts/run-dev.sh            # build a debug copy and launch it
scripts/package.sh            # zip and dmg in dist/ (add --notarize with a Developer ID build)
```

- `SORT_SUPPORT_DIR=/some/folder` keeps test data apart from your real history.
- `SORT_DEMO=1` turns on a screenshot mode controlled with `swift scripts/demo-command.swift <command>`. It never reads the real Keychain. Commands are listed in `Sources/Sort/App/DemoMode.swift`.
- With only the Command Line Tools installed, the scripts build against the macOS 26 SDK, because the newest SDK's SwiftUI macros ship only with Xcode.

Code layout: `Sources/SortCore` holds all the logic and has no UI. That includes discovery, content extraction, the Gemini client, the planner, safe file operations and the activity ledger. `Sources/Sort` is the app: the notch, settings, review and activity windows. Research notes are in [Documentation/ResearchNotes.md](Documentation/ResearchNotes.md).

Issues and pull requests are welcome.

## License

MIT. See [LICENSE](LICENSE).
