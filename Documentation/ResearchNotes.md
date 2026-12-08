# Research notes (verified 2026-12-08)

Facts the implementation depends on. Re-verify before each release; Google moves fast.
Sources: aistudio.google.com/docs/* and /api-reference/* (ai.google.dev now redirects there).

## Gemini REST

- Base: `https://generativelanguage.googleapis.com/v1beta`. Auth header `x-goog-api-key`.
- `GET /models` → `models[]` with `name`, `baseModelId`, `version`, `displayName`, `description`,
  `inputTokenLimit`, `outputTokenLimit`, `supportedGenerationMethods`, `thinking`. Follow `nextPageToken`.
  A 200 only proves the key exists — Sort's "Test connection" also issues a 1-token `generateContent`.
- `POST /models/{id}:generateContent`
  - `contents[].parts[]`: `text`, `inlineData{mimeType,data}`, `fileData{mimeType,fileUri}`.
  - `systemInstruction` (Content, text parts only).
  - `generationConfig.responseMimeType = "application/json"` + `responseJsonSchema`.
  - Do **not** send `temperature/topP/topK` (ignored by Gemini 3.6+/4; future 400).
  - Response: `candidates[].content.parts[].text`, `finishReason`, `promptFeedback.blockReason`,
    `usageMetadata{promptTokenCount,candidatesTokenCount,thoughtsTokenCount,totalTokenCount}`, `modelVersion`.
- Schema keywords not enforced server-side (minLength, maxLength, uniqueItems, …) → validate in app.
- The docs now lead with the newer Interactions API (`POST /interactions`). generateContent remains documented;
  the provider is isolated behind `AIProvider` so switching is local to `GeminiProvider/`.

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

## Models (Dec 2026)

- Cost-efficient tier: `gemini-3.5-flash-lite` (stable). Balanced: `gemini-3.8-flash`. Strong: `gemini-4-*`.
- Sort does not hard-code these: it ranks the live `models.list` by tier pattern (flash-lite < flash < pro/carbon)
  and version. `Sources/SortCore/Resources/model-capabilities.json` carries dated prices for estimates only.

## macOS

- Notch: `NSScreen.safeAreaInsets.top > 0`; width = `frame.width - auxiliaryTopLeftArea.width - auxiliaryTopRightArea.width`.
- Global `NSEvent` monitors for mouse events need no Accessibility permission (key events do).
- `NSPasteboard(name: .drag)` changeCount increments when a drag session starts anywhere.
- Toolchain: Command Line Tools only → no SwiftData macros, no XCTest. Using SQLite3 + Swift Testing.
