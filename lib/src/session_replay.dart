import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'config.dart';
import 'frame_processor.dart';
import 'local_storage.dart';
import 'mask_registry.dart';
import 'models.dart';
import 'uploader.dart';

/// Main entry point for the Session Replay Flutter SDK.
class SessionReplay {
  SessionReplay._();
  static final SessionReplay instance = SessionReplay._();

  final GlobalKey _rootBoundaryKey = GlobalKey();
  final Stopwatch _sessionClock = Stopwatch();
  final List<FrameRecord> _frames = [];
  final List<ReplayLogEvent> _eventBuffer = [];
  final Set<String> _visitedRoutes = {};

  SessionReplayConfig? _config;
  RemoteReplayConfig _remoteConfig = const RemoteReplayConfig();
  LocalReplayStorage? _storage;
  ReplayUploader? _uploader;

  String? _sessionId;
  String? _deviceId;
  String? _userId;
  int _startedAtMs = 0;
  int _frameSeq = 0;
  int? _lastFrameHash;
  String _currentRoute = '/';

  /// Incremented on every `init()` / `stop()` so in-flight isolate captures or
  /// delayed route callbacks from a previous session cannot mutate the new one.
  int _sessionGeneration = 0;

  Timer? _captureTimer;
  Timer? _routeCaptureTimer;
  bool _isCapturing = false;
  bool _uiDirty = true;
  bool _initialized = false;
  bool _manifestDirty = false;

  GlobalKey get rootBoundaryKey => _rootBoundaryKey;
  String? get currentSessionId => _sessionId;
  String? get deviceId => _deviceId;
  bool get isEnabled => _initialized && _remoteConfig.enabled;

  /// Initializes the SDK locally without blocking `runApp()` on network I/O.
  /// Generates a unique session ID, loads the persisted `deviceId`, enforces
  /// local 7-day / 100 MB retention, and kicks off async metadata sync.
  static Future<void> init(SessionReplayConfig config) async {
    await instance._initInternal(config);
  }

  /// Stops recording and flushes buffered events (e.g., on user opt-out / GDPR).
  static Future<void> stop() async {
    await instance._stopInternal();
  }

  /// Updates the user ID attached to the current session (e.g., after login).
  static void setUserId(String? userId) {
    instance._userId = userId;
    unawaited(instance._flushSessionMetadata());
  }

  Future<void> _initInternal(SessionReplayConfig config) async {
    // Flush any previous active session cleanly before starting a new one.
    if (_initialized && _sessionId != null) {
      await _flushBuffers(_sessionId!);
    }

    _sessionGeneration++;
    final gen = _sessionGeneration;

    _config = config;
    _userId = config.userId;
    _sessionId = _generateId('sess');
    _startedAtMs = DateTime.now().millisecondsSinceEpoch;
    _sessionClock
      ..reset()
      ..start();
    _frames.clear();
    _eventBuffer.clear();
    _visitedRoutes
      ..clear()
      ..add(_currentRoute);
    _frameSeq = 0;
    _lastFrameHash = null;
    _uiDirty = true;
    _manifestDirty = false;

    _storage = LocalReplayStorage(
      maxStorageMb: config.maxStorageMb,
      retentionDays: config.retentionDays,
    );
    _deviceId = await _storage!.loadOrCreateDeviceId();
    if (gen != _sessionGeneration) return;

    _uploader?.close();
    _uploader = ReplayUploader(
      config: config,
      storage: _storage!,
      deviceId: _deviceId!,
    );
    _initialized = true;

    await _storage!.enforceRetention(activeSessionId: _sessionId);
    _bufferEvent(type: 'lifecycle', message: 'Session started');
    await _flushBuffers(_sessionId!);

    // Never block app startup on network calls — run sync & pending poll async.
    unawaited(_syncAndPollOnStart(gen));
    _restartCaptureTimer();
  }

  Future<void> _syncAndPollOnStart(int gen) async {
    if (_uploader == null || _sessionId == null || gen != _sessionGeneration) {
      return;
    }
    final rc = await _uploader!.registerSession(
      sessionId: _sessionId!,
      startedAtMs: _startedAtMs,
      userId: _userId,
      routes: _visitedRoutes.toList(),
    );
    if (gen != _sessionGeneration) return;
    if (rc != null) _applyRemoteConfig(rc);
    await _checkPendingUploads(gen);
  }

  Future<void> _stopInternal() async {
    _sessionGeneration++;
    _captureTimer?.cancel();
    _routeCaptureTimer?.cancel();
    _initialized = false;
    final sid = _sessionId;
    if (sid != null) {
      await _flushBuffers(sid);
    }
    _uploader?.close();
    _uploader = null;
  }

  void _applyRemoteConfig(RemoteReplayConfig rc) {
    _remoteConfig = rc;
    if (rc.maxStorageMb != null && _storage != null) {
      _storage!.maxStorageMb = rc.maxStorageMb!;
    }
    if (rc.retentionDays != null && _storage != null) {
      _storage!.retentionDays = rc.retentionDays!;
    }
    _restartCaptureTimer();
  }

  void _restartCaptureTimer() {
    _captureTimer?.cancel();
    if (!isEnabled || _config == null) return;
    final intervalMs = _remoteConfig.captureIntervalMs ??
        _config!.captureInterval.inMilliseconds;
    _captureTimer = Timer.periodic(
      Duration(milliseconds: intervalMs.clamp(500, 10000)),
      (_) => _captureIfDirty(),
    );
  }

  /// Marks the UI as dirty so the next capture tick records a fresh frame.
  void markDirty() {
    _uiDirty = true;
  }

  /// Logs a structured message synced to the session replay timeline.
  static void log(String message, {String level = 'info'}) {
    instance._bufferEvent(type: 'log', level: level, message: message);
  }

  /// Records a route navigation change and triggers an immediate capture.
  void onRouteChanged(String routeName) {
    if (!_initialized) return;
    _currentRoute = routeName;
    _visitedRoutes.add(routeName);
    _uiDirty = true;
    _bufferEvent(
      type: 'route',
      route: routeName,
      message: 'Navigated to $routeName',
    );
    _routeCaptureTimer?.cancel();
    final gen = _sessionGeneration;
    _routeCaptureTimer = Timer(const Duration(milliseconds: 220), () {
      if (gen == _sessionGeneration) {
        _captureIfDirty();
      }
    });
  }

  /// Records a normalized tap coordinate for timeline playback markers.
  void onPointerDown(Offset localPosition, Size rootSize) {
    if (!_initialized) return;
    _uiDirty = true;
    if (!(_config?.autoCaptureTaps ?? true)) return;
    if (rootSize.width <= 0 || rootSize.height <= 0) return;
    _bufferEvent(
      type: 'tap',
      route: _currentRoute,
      x: (localPosition.dx / rootSize.width).clamp(0.0, 1.0),
      y: (localPosition.dy / rootSize.height).clamp(0.0, 1.0),
      message: 'User tap',
    );
  }

  Future<void> onAppResumed() async {
    if (!_initialized) return;
    _uiDirty = true;
    _bufferEvent(type: 'lifecycle', message: 'App resumed');
    await _checkPendingUploads(_sessionGeneration);
  }

  Future<void> onAppPaused() async {
    if (!_initialized || _sessionId == null) return;
    _bufferEvent(type: 'lifecycle', message: 'App paused');
    await _flushBuffers(_sessionId!);
    await _flushSessionMetadata();
  }

  Future<void> _checkPendingUploads(int gen) async {
    if (_uploader == null || gen != _sessionGeneration) return;
    final rc = await _uploader!.pollPendingRequests();
    if (gen != _sessionGeneration) return;
    if (rc != null) _applyRemoteConfig(rc);
  }

  Future<void> _captureIfDirty() async {
    if (!isEnabled || _isCapturing || !_uiDirty || _sessionId == null) return;
    final context = _rootBoundaryKey.currentContext;
    if (context == null) return;
    final renderObj = context.findRenderObject();
    if (renderObj is! RenderRepaintBoundary || !renderObj.hasSize) return;

    final gen = _sessionGeneration;
    final sessionId = _sessionId!;
    final storage = _storage!;

    _isCapturing = true;
    _uiDirty = false;
    ui.Image? snapshot;
    try {
      // Collect active (and visible/on-stage) ReplayMask rects on the EXACT same frame.
      final maskRects =
          ReplayMaskRegistry.instance.collectNormalizedRects(renderObj);
      final pixelRatio = _remoteConfig.pixelRatio ?? _config!.pixelRatio;
      final quality = _remoteConfig.quality ?? _config!.jpegQuality;

      snapshot = await renderObj.toImage(pixelRatio: pixelRatio);
      final byteData =
          await snapshot.toByteData(format: ui.ImageByteFormat.rawRgba);
      final width = snapshot.width;
      final height = snapshot.height;
      // Immediately dispose GPU image before heavy isolate work.
      snapshot.dispose();
      snapshot = null;

      if (byteData == null || gen != _sessionGeneration) return;

      final processed = await processFrameInIsolate(
        RawFrameInput(
          rgbaBytes: byteData.buffer.asUint8List(
            byteData.offsetInBytes,
            byteData.lengthInBytes,
          ),
          width: width,
          height: height,
          masks: maskRects,
          jpegQuality: quality,
          previousHash: _lastFrameHash,
        ),
      );
      if (gen != _sessionGeneration) return;

      final nowOffset = _sessionClock.elapsedMilliseconds;
      if (processed.skippedDuplicate && _frames.isNotEmpty) {
        final prev = _frames.last;
        prev.durationMs = (nowOffset - prev.offsetMs).clamp(500, 300000);
        _manifestDirty = true;
        await _flushEventBufferOnly(sessionId);
        return;
      }

      if (processed.jpegBytes == null) return;
      _lastFrameHash = processed.hash;
      _frameSeq++;
      final fileName = 'frame_${_frameSeq.toString().padLeft(4, '0')}.jpg';

      if (_frames.isNotEmpty) {
        final prev = _frames.last;
        prev.durationMs = (nowOffset - prev.offsetMs).clamp(200, 300000);
      }

      await storage.saveFrame(sessionId, fileName, processed.jpegBytes!);
      if (gen != _sessionGeneration) return;

      _frames.add(
        FrameRecord(
          fileName: fileName,
          offsetMs: nowOffset,
          durationMs: _config!.captureInterval.inMilliseconds,
          wallClockMs: DateTime.now().millisecondsSinceEpoch,
          hash: processed.hash,
          route: _currentRoute,
          width: width,
          height: height,
          sizeBytes: processed.jpegBytes!.length,
        ),
      );
      _manifestDirty = true;
      await _flushBuffers(sessionId);
    } catch (e) {
      if (_config?.enableDebugLogs ?? false) {
        debugPrint('[SessionReplay] capture error: $e');
      }
    } finally {
      snapshot?.dispose();
      _isCapturing = false;
    }
  }

  void _bufferEvent({
    required String type,
    required String message,
    String? level,
    String? route,
    double? x,
    double? y,
  }) {
    if (!_initialized || _sessionId == null) return;
    _eventBuffer.add(
      ReplayLogEvent(
        type: type,
        offsetMs: _sessionClock.elapsedMilliseconds,
        wallClockMs: DateTime.now().millisecondsSinceEpoch,
        message: message,
        level: level,
        route: route ?? _currentRoute,
        x: x,
        y: y,
      ),
    );
  }

  Future<void> _flushEventBufferOnly(String sessionId) async {
    if (_storage == null || _eventBuffer.isEmpty) return;
    final batch = List<ReplayLogEvent>.from(_eventBuffer);
    _eventBuffer.clear();
    await _storage!.appendEventsBatch(sessionId, batch);
  }

  Future<void> _flushBuffers(String sessionId) async {
    if (_storage == null) return;
    await _flushEventBufferOnly(sessionId);
    if (_manifestDirty) {
      _manifestDirty = false;
      await _storage!.writeManifest(sessionId, _frames);
    }
  }

  Future<void> _flushSessionMetadata() async {
    if (_uploader == null || _storage == null || _sessionId == null) return;
    final bytes = await _storage!.getSessionBytes(_sessionId!);
    await _uploader!.registerSession(
      sessionId: _sessionId!,
      startedAtMs: _startedAtMs,
      userId: _userId,
      durationMs: _sessionClock.elapsedMilliseconds,
      frameCount: _frames.length,
      sizeBytes: bytes,
      routes: _visitedRoutes.toList(),
    );
  }

  String _generateId(String prefix) {
    final rand = Random.secure();
    final hex = List.generate(8, (_) => rand.nextInt(16).toRadixString(16)).join();
    return '${prefix}_${DateTime.now().millisecondsSinceEpoch}_$hex';
  }
}

/// Root wrapper widget placed above `MaterialApp` / `CupertinoApp`.
class SessionReplayRoot extends StatefulWidget {
  const SessionReplayRoot({super.key, required this.child});

  final Widget child;

  @override
  State<SessionReplayRoot> createState() => _SessionReplayRootState();
}

class _SessionReplayRootState extends State<SessionReplayRoot>
    with WidgetsBindingObserver {
  static bool _frameCallbackRegistered = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (!_frameCallbackRegistered) {
      _frameCallbackRegistered = true;
      // Lightweight dirty flag whenever Flutter actually paints a frame
      // (captures async DB/API loads like HomeScreen without requiring a tap).
      // captureInterval throttling + FNV-1a dedup still prevent redundant writes.
      WidgetsBinding.instance.addPersistentFrameCallback((_) {
        SessionReplay.instance.markDirty();
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(SessionReplay.instance.onAppResumed());
    } else if (state == AppLifecycleState.paused) {
      unawaited(SessionReplay.instance.onAppPaused());
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (event) {
        final box = SessionReplay.instance.rootBoundaryKey.currentContext
            ?.findRenderObject() as RenderBox?;
        if (box != null && box.hasSize) {
          SessionReplay.instance.onPointerDown(event.localPosition, box.size);
        } else {
          SessionReplay.instance.markDirty();
        }
      },
      onPointerMove: (_) => SessionReplay.instance.markDirty(),
      child: RepaintBoundary(
        key: SessionReplay.instance.rootBoundaryKey,
        child: widget.child,
      ),
    );
  }
}

/// Add to `MaterialApp.navigatorObservers` to capture screen transitions.
class SessionReplayObserver extends NavigatorObserver {
  void _notify(Route<dynamic>? route) {
    final name = route?.settings.name;
    if (name != null && name.isNotEmpty) {
      SessionReplay.instance.onRouteChanged(name);
    } else {
      SessionReplay.instance.markDirty();
    }
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _notify(route);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _notify(previousRoute);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) =>
      _notify(newRoute);
}
