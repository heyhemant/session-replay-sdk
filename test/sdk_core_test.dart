import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:session_replay_sdk/session_replay_sdk.dart';

void main() {
  group('Frame processor', () {
    test('detects duplicate consecutive frames via FNV-1a hash', () {
      const width = 32;
      const height = 32;
      final bytes = Uint8List(width * height * 4)..fillRange(0, width * height * 4, 180);

      final first = processFrameSync(RawFrameInput(
        rgbaBytes: bytes,
        width: width,
        height: height,
        masks: const [],
        jpegQuality: 60,
        previousHash: null,
      ));
      expect(first.skippedDuplicate, isFalse);
      expect(first.jpegBytes, isNotNull);
      expect(first.jpegBytes!.isNotEmpty, isTrue);

      final second = processFrameSync(RawFrameInput(
        rgbaBytes: bytes,
        width: width,
        height: height,
        masks: const [],
        jpegQuality: 60,
        previousHash: first.hash,
      ));
      expect(second.skippedDuplicate, isTrue);
      expect(second.jpegBytes, isNull);
    });

    test('applies ReplayMask redaction before hashing and encoding', () {
      const width = 40;
      const height = 40;
      final bright = Uint8List(width * height * 4)..fillRange(0, width * height * 4, 240);

      final unmasked = processFrameSync(RawFrameInput(
        rgbaBytes: bright,
        width: width,
        height: height,
        masks: const [],
        jpegQuality: 70,
        previousHash: null,
      ));

      final masked = processFrameSync(RawFrameInput(
        rgbaBytes: bright,
        width: width,
        height: height,
        masks: const [MaskRect(left: 0.1, top: 0.1, right: 0.9, bottom: 0.9)],
        jpegQuality: 70,
        previousHash: null,
      ));

      expect(masked.hash, isNot(equals(unmasked.hash)));
      expect(masked.jpegBytes, isNotNull);
    });
  });

  group('RemoteReplayConfig', () {
    test('parses backend remote config payload', () {
      final rc = RemoteReplayConfig.fromJson({
        'enabled': false,
        'captureIntervalMs': 500,
        'pixelRatio': 0.35,
        'quality': 55,
        'maxStorageMb': 80,
        'retentionDays': 5,
      });
      expect(rc.enabled, isFalse);
      expect(rc.captureIntervalMs, 500);
      expect(rc.pixelRatio, 0.35);
      expect(rc.quality, 55);
      expect(rc.maxStorageMb, 80);
      expect(rc.retentionDays, 5);
    });
  });
}
