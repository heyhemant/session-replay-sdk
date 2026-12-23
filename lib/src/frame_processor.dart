import 'dart:isolate';
import 'dart:typed_data';
import 'package:image/image.dart' as img;
import 'models.dart';

class RawFrameInput {
  const RawFrameInput({
    required this.rgbaBytes,
    required this.width,
    required this.height,
    required this.masks,
    required this.jpegQuality,
    required this.previousHash,
  });

  final Uint8List rgbaBytes;
  final int width;
  final int height;
  final List<MaskRect> masks;
  final int jpegQuality;
  final int? previousHash;
}

class ProcessedFrame {
  const ProcessedFrame({
    required this.skippedDuplicate,
    required this.hash,
    this.jpegBytes,
  });

  final bool skippedDuplicate;
  final int hash;
  final Uint8List? jpegBytes;
}

/// Fast sampled FNV-1a hash over raw RGBA pixels.
/// Used on a background isolate to skip identical consecutive frames without
/// burning CPU on full JPEG encoding when the screen is idle.
int computeSampledHash(Uint8List bytes) {
  int hash = 0x811c9dc5;
  final len = bytes.length;
  if (len == 0) return hash;
  // Sample ~2,048 evenly spaced points across the frame.
  final step = len > 8192 ? (len ~/ 2048) : 4;
  for (int i = 0; i < len; i += step) {
    hash ^= bytes[i];
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return hash;
}

/// Offloads masking, duplicate hashing, and JPEG compression to a background
/// Dart isolate so the Flutter UI thread stays smooth (60/120 fps).
Future<ProcessedFrame> processFrameInIsolate(RawFrameInput input) {
  return Isolate.run(() => processFrameSync(input));
}

/// Synchronous core frame pipeline (exposed for unit tests).
ProcessedFrame processFrameSync(RawFrameInput input) {
  if (input.width <= 0 || input.height <= 0 || input.rgbaBytes.isEmpty) {
    return const ProcessedFrame(skippedDuplicate: true, hash: 0);
  }

  final image = img.Image.fromBytes(
    width: input.width,
    height: input.height,
    bytes: input.rgbaBytes.buffer,
    bytesOffset: input.rgbaBytes.offsetInBytes,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );

  // Paint solid redaction rectangles BEFORE hashing/encoding so raw sensitive
  // pixels never leave RAM or get persisted to disk.
  final redactedColor = img.ColorRgba8(18, 18, 22, 255);
  for (final m in input.masks) {
    if (!m.isValid) continue;
    final x1 = (m.left * input.width).floor().clamp(0, input.width - 1);
    final y1 = (m.top * input.height).floor().clamp(0, input.height - 1);
    final x2 = (m.right * input.width).ceil().clamp(0, input.width - 1);
    final y2 = (m.bottom * input.height).ceil().clamp(0, input.height - 1);
    img.fillRect(
      image,
      x1: x1,
      y1: y1,
      x2: x2,
      y2: y2,
      color: redactedColor,
    );
  }

  // Hash directly from the underlying pixel buffer without cloning it.
  final hash = computeSampledHash(image.getBytes());
  if (input.previousHash != null && input.previousHash == hash) {
    return ProcessedFrame(skippedDuplicate: true, hash: hash);
  }

  final jpeg = Uint8List.fromList(
    img.encodeJpg(image, quality: input.jpegQuality.clamp(20, 95)),
  );
  return ProcessedFrame(
    skippedDuplicate: false,
    hash: hash,
    jpegBytes: jpeg,
  );
}
