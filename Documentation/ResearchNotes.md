# Research notes (verified 2026-12-10)

Facts the implementation depends on. Re-verify before each release; Google moves fast.
Sources: aistudio.google.com/docs/* and /api-reference/* (ai.google.dev now redirects there).

## Gemini Decisions API (what Sort classifies with)

Sources: aistudio.google.com/docs/decisions-api, /docs/models/gemini-decision-1, /docs/rate-limits.

- `POST https://generativelanguage.googleapis.com/v1beta/decisions`, header `x-goog-api-key`.
- Body: `model: "gemini-decision-1"`, `input`, `questions`.
  - `input`: a string, or blocks `{type: text|image|document|audio|video, data (base64) | uri, mime_type, resolution?}`.
    `resolution`: low | medium (PDF default) | high | ultra_high. Up to 100 MB base64 per request (50 MB for PDFs),
    15 MB per external URL; Files API URIs accepted. Input token limit 262,144.
  - `questions`: map of name → `{type: noul | choice | score, instructions, criteria?}`.
    `choice` criteria = option ID → description, 2–255 options; keys are sorted alphabetically and ties go to the first.
    Up to 1,000 questions per request over shared input, billed once.
- Answers: `answers.<name>` with `choice`, `probabilities` (sum to 1) and `confidence`; `noul` for yes/no.
  A choice always spreads probability across the options, even when none fits → Sort adds a catch-all `none` option.
- `usage.total_input_tokens`, `total_output_tokens` (always 0).
- Price: $0.10 per 1M input tokens (paid tier), free of charge on the free tier. No output tokens.
  Free-tier data is used to improve Google's products; paid-tier data isn't.
- Rate limits (per project): free 200 RPM / 50,000 TPM / 10,000 RPD; tier 1 4,500 RPM.
- Not supported: Batch API, context caching. No generated text, so no new folder names, renames or explanations.

Sort's measurements (Tools/SortEval, 48 labelled files, 2026-12-10):
- Comparison harness: Decisions API 48/48 in both complete runs (13–49 s, ~$0.003); Gemini 3.5 Flash-Lite with
  `generateContent` 45–46/48 (34–73 s, ~$0.026), its misses mostly invented subfolders.
- Shipped pipeline (catch-all option, profile descriptions): 47/48 in each of 3 runs, 5–7 s per batch at 8 concurrent
  requests, 37,096 input tokens (~$0.0037). The one miss, an abstract wallpaper, was answered "none" → review.
  41/41 answers with confidence ≥ 0.9 were correct.

Jev comparison (`sort-eval --jev`, 12 Dec 2026, 3 runs, same engine, folders, instructions and "none" option):
- Decisions, text + files (as shipped): 47/48 each run, 2.9–3.6 s, 37,130 tokens, $0.0037. Miss → review.
- Decisions, text cards only: 47/48 each run, 2.3–2.7 s, median request 0.32–0.42 s, 33,111 tokens, $0.0033.
- Jev 1.14 (`api.typesafe.ai/v1/systemone`, Bearer key, $0.042/M input), text cards only: 45–47/48, 1.7 s,
  median request 0.27 s, 48,028 tokens for the same text, $0.0020. Every miss was a photo or audio file
  with no text, answered "none" → review. No model filed anything in a wrong folder; all ≥ 0.9 answers correct.

## Gemini REST (Files API and errors)

- Base: `https://generativelanguage.googleapis.com/v1beta`. Auth header `x-goog-api-key`.
- Sort no longer uses `generateContent` or `models.list`; see git history before 2026-12-10 for those notes.

## Files API

- Start: `POST /upload/v1beta/files` with `X-Goog-Upload-Protocol: resumable`, `X-Goog-Upload-Command: start`,
  `X-Goog-Upload-Header-Content-Length`, `X-Goog-Upload-Header-Content-Type`, JSON body `{"file":{"display_name":…}}`.
  Upload URL returned in `x-goog-upload-url` response header.
- Upload: POST bytes to that URL with `X-Goog-Upload-Offset: 0`, `X-Goog-Upload-Command: upload, finalize`.
- Poll `GET /v1beta/{name}` until `state == ACTIVE` (PROCESSING/FAILED). `DELETE /v1beta/{name}` afterwards.
- 2 GB per file, auto-deleted after 48 h.

## Limits

- Inline total request < 20 MB (images, audio, video). PDFs/Office docs: 50 MB per file.
- Images: png, jpeg, webp, heic, heif. Audio: wav, mp3, aiff, aac, ogg, flac, mpeg, m4a, opus, webm.
  Video: mp4, mpeg, mov, avi, x-flv, mpg, webm, wmv, 3gpp. Documents: pdf; docx/xlsx/pptx/odt/… accepted.
- Text-like formats (txt, md, html, xml, csv, code) are sent as text.

## Errors

- Two documented error shapes: legacy `{"error":{"code":429,"status":"RESOURCE_EXHAUSTED","message":…}}`
  and newer `{"error":{"code":"rate_limit_exceeded","message":…}}`. Parser accepts both.
- Retry with exponential backoff + jitter on 408/429/5xx; never on 400/401/402/403.

## macOS

- Notch: `NSScreen.safeAreaInsets.top > 0`; width = `frame.width - auxiliaryTopLeftArea.width - auxiliaryTopRightArea.width`.
- Global `NSEvent` monitors for mouse events need no Accessibility permission (key events do).
- `NSPasteboard(name: .drag)` changeCount increments when a drag session starts anywhere.
- Toolchain: Command Line Tools only → no SwiftData macros, no XCTest. Using SQLite3 + Swift Testing.
