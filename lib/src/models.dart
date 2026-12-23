class FrameRecord {
  FrameRecord({
    required this.fileName,
    required this.offsetMs,
    required this.durationMs,
    required this.wallClockMs,
    required this.hash,
    this.route,
    this.width,
    this.height,
    this.sizeBytes,
  });

  final String fileName;
  final int offsetMs;
  int durationMs;
  final int wallClockMs;
  final int hash;
  final String? route;
  final int? width;
  final int? height;
  final int? sizeBytes;

  Map<String, dynamic> toJson() => {
        'fileName': fileName,
        'offsetMs': offsetMs,
        'durationMs': durationMs,
        'wallClockMs': wallClockMs,
        if (route != null) 'route': route,
        if (width != null) 'width': width,
        if (height != null) 'height': height,
        if (sizeBytes != null) 'sizeBytes': sizeBytes,
      };
}

class ReplayLogEvent {
  const ReplayLogEvent({
    required this.type,
    required this.offsetMs,
    required this.wallClockMs,
    required this.message,
    this.level,
    this.route,
    this.x,
    this.y,
    this.meta,
  });

  final String type; // 'log' | 'route' | 'tap' | 'lifecycle' | 'error'
  final int offsetMs;
  final int wallClockMs;
  final String message;
  final String? level;
  final String? route;
  final double? x;
  final double? y;
  final Map<String, dynamic>? meta;

  Map<String, dynamic> toJson() => {
        'type': type,
        'offsetMs': offsetMs,
        'wallClockMs': wallClockMs,
        'message': message,
        if (level != null) 'level': level,
        if (route != null) 'route': route,
        if (x != null) 'x': x,
        if (y != null) 'y': y,
        if (meta != null) 'meta': meta,
      };
}

/// Normalized rectangle (in [0..1] relative to the root RepaintBoundary)
/// to paint solid redaction over before the frame touches disk.
class MaskRect {
  const MaskRect({
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  });

  final double left;
  final double top;
  final double right;
  final double bottom;

  bool get isValid => right > left && bottom > top;
}
