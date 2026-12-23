import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'models.dart';

/// Local storage inside `ApplicationCacheDirectory` (automatically excluded
/// from iOS iCloud backup by OS policy) with dual eviction:
///   1. TTL retention (default 7 days)
///   2. Hard disk budget cap (default 100 MB LRU)
class LocalReplayStorage {
  LocalReplayStorage({
    required this.maxStorageMb,
    required this.retentionDays,
  });

  int maxStorageMb;
  int retentionDays;

  Directory? _rootDir;
  final List<ReplayLogEvent> _pendingEvents = [];
  String? _pendingEventsSessionId;

  Future<Directory> _ensureRoot() async {
    if (_rootDir != null) return _rootDir!;
    final cacheDir = await getApplicationCacheDirectory();
    final dir = Directory(p.join(cacheDir.path, 'session_replay'));
    await dir.create(recursive: true);
    _rootDir = dir;
    return dir;
  }

  /// Persists a stable device identifier across app cold launches so backend
  /// fallback polling (`GET /v1/sessions/pending?deviceId=...`) continues to
  /// discover requested uploads after the user closes and reopens the app.
  Future<String> loadOrCreateDeviceId() async {
    final root = await _ensureRoot();
    final file = File(p.join(root.path, '.device_id'));
    if (await file.exists()) {
      final existing = (await file.readAsString()).trim();
      if (existing.isNotEmpty) return existing;
    }
    final rand = Random.secure();
    final hex = List.generate(12, (_) => rand.nextInt(16).toRadixString(16)).join();
    final created = 'dev_$hex';
    await file.writeAsString(created, flush: true);
    return created;
  }

  Future<Directory> sessionDir(String sessionId) async {
    final root = await _ensureRoot();
    final dir = Directory(p.join(root.path, sessionId));
    await dir.create(recursive: true);
    return dir;
  }

  Future<File> saveFrame(
    String sessionId,
    String fileName,
    Uint8List bytes,
  ) async {
    final dir = await sessionDir(sessionId);
    final file = File(p.join(dir.path, fileName));
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  /// Buffers events in memory to avoid fsync pressure on every user tap.
  /// Call [flushEvents] periodically (e.g., on frame capture or app pause).
  void bufferEvent(String sessionId, ReplayLogEvent event) {
    if (_pendingEventsSessionId != null &&
        _pendingEventsSessionId != sessionId) {
      _pendingEvents.clear();
    }
    _pendingEventsSessionId = sessionId;
    _pendingEvents.add(event);
  }

  /// Flushes any buffered events for [sessionId] in a single append write.
  Future<void> flushEvents(String sessionId) async {
    if (_pendingEvents.isEmpty || _pendingEventsSessionId != sessionId) {
      return;
    }
    final batch = List<ReplayLogEvent>.from(_pendingEvents);
    _pendingEvents.clear();
    await appendEventsBatch(sessionId, batch);
  }

  /// Writes a batch of buffered events in a single append operation to avoid
  /// fsyncing the main isolate event loop on every tap.
  Future<void> appendEventsBatch(
    String sessionId,
    List<ReplayLogEvent> events,
  ) async {
    if (events.isEmpty) return;
    final dir = await sessionDir(sessionId);
    final file = File(p.join(dir.path, 'events.jsonl'));
    final buf = StringBuffer();
    for (final e in events) {
      buf.writeln(jsonEncode(e.toJson()));
    }
    await file.writeAsString(
      buf.toString(),
      mode: FileMode.append,
      flush: true,
    );
  }

  Future<void> writeManifest(
    String sessionId,
    List<FrameRecord> frames,
  ) async {
    final dir = await sessionDir(sessionId);
    final file = File(p.join(dir.path, 'frames.jsonl'));
    final buf = StringBuffer();
    for (final f in frames) {
      buf.writeln(jsonEncode(f.toJson()));
    }
    await file.writeAsString(buf.toString(), flush: true);
  }

  Future<List<Map<String, dynamic>>> readJsonLines(
    String sessionId,
    String fileName,
  ) async {
    final dir = await sessionDir(sessionId);
    final file = File(p.join(dir.path, fileName));
    if (!await file.exists()) return [];
    final lines = await file.readAsLines();
    final out = <Map<String, dynamic>>[];
    for (final line in lines) {
      final t = line.trim();
      if (t.isEmpty) continue;
      try {
        out.add(jsonDecode(t) as Map<String, dynamic>);
      } catch (_) {}
    }
    return out;
  }

  Future<List<File>> listFrameFiles(String sessionId) async {
    final dir = await sessionDir(sessionId);
    if (!await dir.exists()) return [];
    final files = await dir
        .list()
        .where((e) => e is File && e.path.endsWith('.jpg'))
        .cast<File>()
        .toList();
    files.sort((a, b) => a.path.compareTo(b.path));
    return files;
  }

  Future<int> getSessionBytes(String sessionId) async {
    final dir = await sessionDir(sessionId);
    return _directoryBytes(dir);
  }

  /// Runs both 7-day TTL deletion and LRU max-size cap eviction.
  Future<void> enforceRetention({String? activeSessionId}) async {
    final root = await _ensureRoot();
    final cutoff = DateTime.now().subtract(Duration(days: retentionDays));

    final entries = <({Directory dir, DateTime modified, int bytes})>[];
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory) continue;
      final name = p.basename(entity.path);
      final stat = await entity.stat();
      if (name != activeSessionId && stat.modified.isBefore(cutoff)) {
        await entity.delete(recursive: true);
        continue;
      }
      entries.add((
        dir: entity,
        modified: stat.modified,
        bytes: await _directoryBytes(entity),
      ));
    }

    final maxBytes = maxStorageMb * 1024 * 1024;
    int totalBytes = entries.fold(0, (sum, e) => sum + e.bytes);
    if (totalBytes <= maxBytes) return;

    // Delete oldest sessions first (LRU).
    entries.sort((a, b) => a.modified.compareTo(b.modified));
    for (final entry in entries) {
      if (totalBytes <= maxBytes) break;
      if (p.basename(entry.dir.path) == activeSessionId) continue;
      await entry.dir.delete(recursive: true);
      totalBytes -= entry.bytes;
    }
  }

  Future<int> _directoryBytes(Directory dir) async {
    if (!await dir.exists()) return 0;
    int total = 0;
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        total += await entity.length();
      }
    }
    return total;
  }
}
