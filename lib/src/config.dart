/// Configuration passed to `SessionReplay.init(...)`.
class SessionReplayConfig {
  const SessionReplayConfig({
    required this.apiKey,
    required this.endpoint,
    this.userId,
    this.appVersion,
    this.pushToken,
    this.captureInterval = const Duration(milliseconds: 1000),
    this.pixelRatio = 0.4,
    this.jpegQuality = 60,
    this.maxStorageMb = 100,
    this.retentionDays = 7,
    this.autoCaptureTaps = true,
    this.enableDebugLogs = false,
  });

  /// Write-only SDK key sent via the `X-API-Key` header.
  final String apiKey;

  /// Base URL of the Session Replay backend (e.g. `https://replay.example.com`).
  final String endpoint;

  /// Optional authenticated user identifier attached to the session.
  final String? userId;

  /// App version string (e.g. `2.4.1`).
  final String? appVersion;

  /// Optional FCM/APNs token so the backend can dispatch silent pushes.
  final String? pushToken;

  /// Minimum interval between consecutive frame captures while the UI changes.
  /// Defaults to 1000ms (1 FPS), matching Sentry's mobile best practice.
  /// Can be lowered to 500ms if desired.
  final Duration captureInterval;

  /// Scaling ratio for `RenderRepaintBoundary.toImage(pixelRatio: ...)`.
  /// 0.35–0.5 keeps snapshots fast and lightweight (~mdpi).
  final double pixelRatio;

  /// Lossy JPEG compression quality (1–100).
  final int jpegQuality;

  /// Hard cap for local session storage before LRU eviction kicks in.
  final int maxStorageMb;

  /// Local TTL retention window before old sessions are deleted on-device.
  final int retentionDays;

  /// Whether to record tap coordinates (normalized 0..1) for the timeline.
  final bool autoCaptureTaps;

  /// Print diagnostic messages in debug builds.
  final bool enableDebugLogs;
}

/// Dynamic config returned by the backend during metadata sync / pending poll.
/// Acts as an instant production kill-switch without requiring an app release.
class RemoteReplayConfig {
  const RemoteReplayConfig({
    this.enabled = true,
    this.captureIntervalMs,
    this.pixelRatio,
    this.quality,
    this.maxStorageMb,
    this.retentionDays,
  });

  final bool enabled;
  final int? captureIntervalMs;
  final double? pixelRatio;
  final int? quality;
  final int? maxStorageMb;
  final int? retentionDays;

  factory RemoteReplayConfig.fromJson(Map<String, dynamic> json) =>
      RemoteReplayConfig(
        enabled: (json['enabled'] as bool?) ?? true,
        captureIntervalMs: (json['captureIntervalMs'] as num?)?.toInt(),
        pixelRatio: (json['pixelRatio'] as num?)?.toDouble(),
        quality: (json['quality'] as num?)?.toInt(),
        maxStorageMb: (json['maxStorageMb'] as num?)?.toInt(),
        retentionDays: (json['retentionDays'] as num?)?.toInt(),
      );
}
