import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'config.dart';
import 'local_storage.dart';

/// Handles metadata registration, fallback pending-request polling (with remote
/// config updates), and parallel chunked upload of requested session frames.
class ReplayUploader {
  ReplayUploader({
    required this.config,
    required this.storage,
    required this.deviceId,
    http.Client? client,
  }) : _client = client ?? http.Client();

  final SessionReplayConfig config;
  final LocalReplayStorage storage;
  final String deviceId;
  final http.Client _client;

  final Set<String> _inFlightUploads = {};

  static const Duration _metaTimeout = Duration(seconds: 8);
  static const Duration _frameTimeout = Duration(seconds: 20);
  static const int _uploadBatchSize = 3;

  String get _baseUrl => config.endpoint.endsWith('/')
      ? config.endpoint.substring(0, config.endpoint.length - 1)
      : config.endpoint;

  Map<String, String> get _authHeaders => {
        'X-API-Key': config.apiKey,
        'Content-Type': 'application/json',
      };

  Future<RemoteReplayConfig?> registerSession({
    required String sessionId,
    required int startedAtMs,
    String? userId,
    int? endedAtMs,
    int durationMs = 0,
    int frameCount = 0,
    int sizeBytes = 0,
    List<String> routes = const [],
  }) async {
    try {
      final res = await _client
          .post(
            Uri.parse('$_baseUrl/v1/sessions'),
            headers: _authHeaders,
            body: jsonEncode({
              'sessionId': sessionId,
              'deviceId': deviceId,
              'userId': userId ?? config.userId,
              'platform': Platform.operatingSystem,
              'appVersion': config.appVersion,
              'osVersion': Platform.operatingSystemVersion,
              'pushToken': config.pushToken,
              'startedAtMs': startedAtMs,
              'endedAtMs': endedAtMs,
              'durationMs': durationMs,
              'frameCount': frameCount,
              'sizeBytes': sizeBytes,
              'routes': routes,
            }),
          )
          .timeout(_metaTimeout);

      if (res.statusCode >= 200 && res.statusCode < 300) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        final rc = data['remoteConfig'] is Map<String, dynamic>
            ? RemoteReplayConfig.fromJson(
                data['remoteConfig'] as Map<String, dynamic>,
              )
            : null;
        if (data['uploadRequested'] == true) {
          await uploadSession(sessionId, durationMs: durationMs);
        }
        return rc;
      }
    } catch (e) {
      if (config.enableDebugLogs) {
        debugPrint('[SessionReplay] registerSession failed: $e');
      }
    }
    return null;
  }

  /// Checks if the admin requested any session from this device.
  /// Called on SDK init and whenever the app resumes to foreground.
  Future<RemoteReplayConfig?> pollPendingRequests() async {
    try {
      final uri = Uri.parse('$_baseUrl/v1/sessions/pending')
          .replace(queryParameters: {'deviceId': deviceId});
      final res = await _client
          .get(uri, headers: {'X-API-Key': config.apiKey})
          .timeout(_metaTimeout);
      if (res.statusCode != 200) return null;

      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final ids = (data['requestedSessionIds'] as List<dynamic>? ?? [])
          .map((e) => e.toString())
          .toList();
      for (final id in ids) {
        await uploadSession(id);
      }

      if (data['remoteConfig'] is Map<String, dynamic>) {
        return RemoteReplayConfig.fromJson(
          data['remoteConfig'] as Map<String, dynamic>,
        );
      }
    } catch (e) {
      if (config.enableDebugLogs) {
        debugPrint('[SessionReplay] pollPendingRequests failed: $e');
      }
    }
    return null;
  }

  /// Uploads all compressed JPEG frames in parallel batches, then submits the
  /// manifest (`frames.jsonl`) and logs (`events.jsonl`).
  Future<void> uploadSession(String sessionId, {int? durationMs}) async {
    if (!_inFlightUploads.add(sessionId)) return;
    try {
      await storage.flushEvents(sessionId);
      final frameFiles = await storage.listFrameFiles(sessionId);
      final rawManifest = await storage.readJsonLines(sessionId, 'frames.jsonl');
      final events = await storage.readJsonLines(sessionId, 'events.jsonl');

      final filesByName = <String, File>{
        for (final f in frameFiles) p.basename(f.path): f,
      };
      final List<Map<String, dynamic>> manifest;
      final List<File> filesToUpload;
      if (rawManifest.isNotEmpty) {
        manifest = rawManifest
            .where((e) => filesByName.containsKey(e['fileName']))
            .toList();
        final seen = <String>{};
        filesToUpload = <File>[];
        for (final e in manifest) {
          final name = e['fileName'] as String;
          if (seen.add(name)) {
            filesToUpload.add(filesByName[name]!);
          }
        }
      } else {
        manifest = const [];
        filesToUpload = frameFiles;
      }

      if (filesToUpload.isEmpty) {
        // Notify backend instead of leaving session stuck in REQUESTED forever.
        await _client
            .post(
              Uri.parse('$_baseUrl/v1/sessions/$sessionId/complete-upload'),
              headers: _authHeaders,
              body: jsonEncode({
                'frames': const [],
                'events': events,
                if (durationMs != null) 'durationMs': durationMs,
                'endedAtMs': DateTime.now().millisecondsSinceEpoch,
              }),
            )
            .timeout(_metaTimeout);
        return;
      }

      // Parallel upload in bounded batches of 3 to speed up multi-frame transfers.
      for (int i = 0; i < filesToUpload.length; i += _uploadBatchSize) {
        final batch = filesToUpload.skip(i).take(_uploadBatchSize).toList();
        await Future.wait(batch.map((file) => _uploadSingleFrame(sessionId, file)));
      }

      final completeRes = await _client
          .post(
            Uri.parse('$_baseUrl/v1/sessions/$sessionId/complete-upload'),
            headers: _authHeaders,
            body: jsonEncode({
              'frames': manifest,
              'events': events,
              if (durationMs != null) 'durationMs': durationMs,
              'endedAtMs': DateTime.now().millisecondsSinceEpoch,
            }),
          )
          .timeout(_metaTimeout);

      if (completeRes.statusCode < 200 || completeRes.statusCode >= 300) {
        throw HttpException(
          'complete-upload failed (${completeRes.statusCode})',
        );
      }
    } catch (e) {
      if (config.enableDebugLogs) {
        debugPrint('[SessionReplay] uploadSession($sessionId) failed: $e');
      }
    } finally {
      _inFlightUploads.remove(sessionId);
    }
  }

  Future<void> _uploadSingleFrame(String sessionId, File file) async {
    final fileName = p.basename(file.path);
    final bytes = await file.readAsBytes();
    final uri = Uri.parse('$_baseUrl/v1/sessions/$sessionId/frames')
        .replace(queryParameters: {'fileName': fileName});
    final res = await _client
        .post(
          uri,
          headers: {
            'X-API-Key': config.apiKey,
            'Content-Type': 'image/jpeg',
          },
          body: bytes,
        )
        .timeout(_frameTimeout);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw HttpException('Frame upload failed (${res.statusCode})');
    }
  }

  void close() {
    _client.close();
  }
}
