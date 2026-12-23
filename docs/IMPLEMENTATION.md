# SDK Implementation Guide

## Architecture Overview

```text
SessionReplayRoot (RepaintBoundary + Listener + WidgetsBindingObserver)
   │
   ├─► ReplayMaskRegistry ──► normalized MaskRects (skips Offstage / opacity 0)
   │
   ├─► _captureIfDirty() ──► RenderRepaintBoundary.toImage(pixelRatio)
   │                             └─► rawRgba bytes + immediate image.dispose()
   │                                    │
   │                                    ▼ (Dart background Isolate.run)
   │                         processFrameSync():
   │                           1. Guard width/height > 0
   │                           2. Paint solid dark rects over MaskRects
   │                           3. Fast sampled FNV-1a hash (in-place view)
   │                           4. Skip duplicate frames (extend prev durationMs)
   │                           5. Compress to lossy JPEG
   │                                    │
   │                                    ▼
   ├─► LocalReplayStorage (ApplicationCacheDirectory/session_replay/<sessionId>/)
   │      ├─ frame_0001.jpg ...
   │      ├─ frames.jsonl  (append/debounced manifest with monotonic offsetMs)
   │      └─ events.jsonl  (buffered log/route/tap/lifecycle events)
   │
   └─► ReplayUploader (non-blocking HTTP w/ timeouts + parallel batch of 3)
          ├─ POST /v1/sessions
          ├─ GET  /v1/sessions/pending?deviceId=...
          ├─ POST /v1/sessions/:id/frames?fileName=...
          └─ POST /v1/sessions/:id/complete-upload
```

## Key Engineering Decisions

1. **Zero UI Thread Blocking**: `toImage()` and `toByteData(rawRgba)` run minimally on the UI thread, then `snapshot.dispose()` releases GPU memory immediately before handing bytes to `Isolate.run`.
2. **Same-Frame Mask Redaction**: Mask rects are computed in the exact same frame tick as `toImage()` and drawn onto the raw buffer **before** hashing and encoding so sensitive pixels never touch disk.
3. **Offstage / `IndexedStack` Safety**: `_isEffectivelyVisible()` walks ancestor render objects and skips masks inside `RenderOffstage(offstage: true)` or `RenderOpacity(opacity <= 0.01)` so inactive bottom-nav tabs never mask the active screen.
4. **Generation Guard**: Every async capture and delayed route callback verifies `gen == _sessionGeneration`, preventing frames from an old session from leaking into a new session after `init()` / `stop()`.
5. **Dual Local Eviction**: On startup, `enforceRetention()` removes sessions older than `retentionDays` (default `7`) and then applies LRU eviction if total disk usage exceeds `maxStorageMb` (default `100 MB`).
6. **iCloud-Safe Storage**: Uses `getApplicationCacheDirectory()`, which iOS automatically excludes from iCloud backups.

## Known Limitations & Roadmap
- **PlatformViews** (`WebView`, `GoogleMap`, `VideoPlayer`) render blank in `RepaintBoundary.toImage()`. Add native `PixelCopy` (Android) / `drawHierarchy` (iOS) if your app depends heavily on them.
- **Native Encoder Bridge**: For even smaller files and lower CPU, swap pure-Dart `image` JPEG encoding for a `MethodChannel` bridge calling Android `Bitmap.compress(WEBP_LOSSY)` / iOS `UIImage.jpegData`.
- **Encryption at Rest**: Wrap `.jpg` and `.jsonl` writes with AES-GCM backed by Android Keystore / iOS Keychain for regulated apps.
- **Snapshot Consistency During Upload**: Read `frames.jsonl` and `events.jsonl` at the *start* of `uploadSession()` rather than after uploading frames so new frames captured mid-upload don't create manifest/file count skew.
