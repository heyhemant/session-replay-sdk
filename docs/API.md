# SDK API Reference

Public exports from `package:session_replay_sdk/session_replay_sdk.dart`.

---

## `SessionReplay` (Singleton)

| Method / Getter | Signature | Description |
| --- | --- | --- |
| `init` | `static Future<void> init(SessionReplayConfig config)` | Initializes storage, loads/creates persistent `deviceId`, generates a unique `sessionId`, runs local retention sweep, and triggers non-blocking backend sync + pending upload poll. |
| `stop` | `static Future<void> stop()` | Stops capture timers, flushes buffered events and manifest, invalidates in-flight isolates via `_sessionGeneration`, and closes the HTTP client (useful for GDPR/consent opt-out). |
| `setUserId` | `static void setUserId(String? userId)` | Updates the user ID attached to metadata syncs (e.g., after login). |
| `log` | `static void log(String message, {String level = 'info'})` | Buffers a structured log event (`info`, `warn`, `error`) synced to the replay timeline with monotonic `sessionOffsetMs`. |
| `currentSessionId` | `String? get currentSessionId` | Active session ID (`sess_<timestamp>_<hex>`). |
| `isEnabled` | `bool get isEnabled` | `true` when initialized and not disabled by remote config. |

---

## `SessionReplayConfig`

| Field | Type | Default | Description |
| --- | --- | --- | --- |
| `apiKey` | `String` | *required* | Write-only SDK key sent via `X-API-Key` header. |
| `endpoint` | `String` | *required* | Backend base URL (e.g., `http://192.168.1.10:8080`). |
| `userId` | `String?` | `null` | Optional user identifier. |
| `appVersion` | `String?` | `null` | App version string reported in session metadata. |
| `pushToken` | `String?` | `null` | Optional FCM/APNs token for silent push wakeup. |
| `captureInterval` | `Duration` | `1000ms` | Minimum interval between captures while UI is dirty (clamped `500ms–10s`). |
| `pixelRatio` | `double` | `0.4` | Downscale ratio passed to `RenderRepaintBoundary.toImage(...)`. |
| `jpegQuality` | `int` | `60` | Lossy JPEG quality (`20–95`). |
| `maxStorageMb` | `int` | `100` | Local disk budget before LRU eviction removes oldest sessions. |
| `retentionDays` | `int` | `7` | Local TTL retention before expired sessions are deleted. |
| `autoCaptureTaps` | `bool` | `true` | Records normalized `(x, y)` tap markers for the timeline. |
| `enableDebugLogs` | `bool` | `false` | Enables diagnostic `debugPrint` output. |

---

## `RemoteReplayConfig`

Returned by the backend on `POST /v1/sessions` and `GET /v1/sessions/pending`:

```json
{
  "enabled": true,
  "captureIntervalMs": 1000,
  "pixelRatio": 0.4,
  "quality": 60,
  "maxStorageMb": 100,
  "retentionDays": 7
}
```

---

## Widgets & Observers

### `SessionReplayRoot`
Wrap your app root (`MaterialApp` / `CupertinoApp`) inside `SessionReplayRoot`. It provides:
- A `RepaintBoundary` keyed by `SessionReplay.instance.rootBoundaryKey`.
- A translucent `Listener` for pointer activity and normalized tap markers.
- A `WidgetsBindingObserver` that flushes state on `paused` and polls pending requests on `resumed`.

### `SessionReplayObserver`
Add to `MaterialApp.navigatorObservers` to record route changes (`didPush`, `didPop`, `didReplace`) and trigger a debounced capture (`220ms`) once transitions settle.

### `ReplayMask`
Wrap any sensitive widget (cards, OTP fields, tokens, balances, PII):

```dart
ReplayMask(
  child: Text(secretValue),
)
```

`ReplayMask` never alters what the user sees on screen; it registers its `RenderBox` with `ReplayMaskRegistry` so its exact bounds are painted solid dark on the off-screen buffer **before** hashing or writing to disk.
