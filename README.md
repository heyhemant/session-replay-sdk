# Session Replay SDK (`session_replay_sdk`)

Performance-first, **on-demand Session Replay** pub package for Flutter mobile applications.

Sessions are captured locally on the device as compressed, **PII-redacted JPEG frames** alongside structured logs and tap markers, and uploaded **only when requested by an admin** from the dashboard.

## Highlights
- **Adaptive Capture**: Captures on route transitions, pointer activity, and dirty UI ticks (default `1000ms` / 1 FPS, configurable down to `500ms`).
- **Off-Main-Thread Isolate Pipeline**: Immediately disposes `ui.Image` after RGBA readback, then runs redaction, **FNV-1a duplicate frame skipping**, and JPEG compression inside `Isolate.run`.
- **Zero-Leak Masking (`ReplayMask`)**: Projects mounted, visible mask bounds into normalized coordinates on the **same frame** as capture (skipping `Offstage`/`IndexedStack` hidden tabs) and paints solid redaction blocks **before** hashing or saving to disk.
- **Dual Local Eviction**: Stores sessions inside `getApplicationCacheDirectory()` (excluded from iOS iCloud backup) with **7-day TTL** and **100 MB LRU cap**.
- **Persisted Device ID & Non-Blocking Startup**: Persists a stable per-install `deviceId` across cold restarts and registers sessions asynchronously so `runApp()` is never stalled offline.
- **Remote Kill-Switch**: Dynamically applies backend config (`enabled`, `captureIntervalMs`, `pixelRatio`, `quality`, `maxStorageMb`, `retentionDays`) without shipping an app release.

## Documentation
- **[API Reference](docs/API.md)** — Public classes, widgets, configuration options, and remote config schema.
- **[Implementation Guide](docs/IMPLEMENTATION.md)** — Internal architecture, frame capture pipeline, masking mechanics, storage layout, and production notes.

## Quick Start

```yaml
dependencies:
  session_replay_sdk:
    path: ../session-replay-sdk
```

```dart
import 'package:flutter/material.dart';
import 'package:session_replay_sdk/session_replay_sdk.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SessionReplay.init(
    const SessionReplayConfig(
      apiKey: 'YOUR_WRITE_ONLY_SDK_KEY',
      endpoint: 'https://replay.example.com',
      userId: 'usr_123',
      appVersion: '1.0.0',
      captureInterval: Duration(milliseconds: 1000),
      pixelRatio: 0.4,
      jpegQuality: 60,
    ),
  );
  runApp(const SessionReplayRoot(child: MyApp()));
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorObservers: [SessionReplayObserver()],
      home: Scaffold(
        body: ReplayMask(
          child: const Text('4111 •••• •••• 1111'),
        ),
      ),
    );
  }
}
```

## Testing

```bash
flutter pub get
flutter analyze
flutter test
```
