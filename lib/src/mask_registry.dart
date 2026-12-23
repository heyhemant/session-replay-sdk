import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'models.dart';

/// Registry of active [ReplayMask] render objects.
/// At screenshot capture time (same frame), we read each mounted mask's global
/// bounds and project them into normalized [MaskRect] coordinates relative to
/// the root [RenderBox]. Those rectangles are painted solid black on the off-screen
/// bitmap BEFORE compression or disk write — zero sensitive pixel leakage.
class ReplayMaskRegistry {
  ReplayMaskRegistry._();
  static final ReplayMaskRegistry instance = ReplayMaskRegistry._();

  final Set<RenderObject> _maskedObjects = {};

  void register(RenderObject object) {
    _maskedObjects.add(object);
  }

  void unregister(RenderObject object) {
    _maskedObjects.remove(object);
  }

  int get activeCount => _maskedObjects.length;

  /// Computes normalized [0..1] mask rects relative to [rootBox].
  List<MaskRect> collectNormalizedRects(RenderBox rootBox) {
    if (!rootBox.attached || !rootBox.hasSize) return const [];
    final rootSize = rootBox.size;
    if (rootSize.width <= 0 || rootSize.height <= 0) return const [];

    final rects = <MaskRect>[];
    for (final obj in List<RenderObject>.from(_maskedObjects)) {
      if (!obj.attached || obj is! RenderBox || !obj.hasSize) {
        continue;
      }
      if (_isHiddenByAncestor(obj, rootBox)) {
        continue;
      }
      final box = obj;
      if (box.size.isEmpty) continue;

      try {
        final topLeft = box.localToGlobal(Offset.zero, ancestor: rootBox);
        final bottomRight = box.localToGlobal(
          Offset(box.size.width, box.size.height),
          ancestor: rootBox,
        );

        final l = (topLeft.dx / rootSize.width).clamp(0.0, 1.0);
        final t = (topLeft.dy / rootSize.height).clamp(0.0, 1.0);
        final r = (bottomRight.dx / rootSize.width).clamp(0.0, 1.0);
        final b = (bottomRight.dy / rootSize.height).clamp(0.0, 1.0);

        final rect = MaskRect(left: l, top: t, right: r, bottom: b);
        if (rect.isValid) {
          rects.add(rect);
        }
      } catch (_) {
        // Ignore boxes detached from rootBox (e.g. during route teardown).
      }
    }
    return rects;
  }

  /// Checks whether [node] sits inside a hidden `Offstage` subtree (common in
  /// `IndexedStack` / bottom navigation tabs where inactive pages remain mounted).
  bool _isHiddenByAncestor(RenderObject node, RenderBox rootBox) {
    RenderObject? current = node.parent;
    while (current != null && current != rootBox) {
      if (current is RenderOffstage && current.offstage) {
        return true;
      }
      current = current.parent;
    }
    return false;
  }
}

/// Wrap any sensitive widget (credit cards, OTPs, PII, tokens, profile data)
/// with [ReplayMask] to guarantee it is redacted in captured session replays
/// without affecting what the user sees on screen.
class ReplayMask extends SingleChildRenderObjectWidget {
  const ReplayMask({super.key, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderReplayMask();
}

class _RenderReplayMask extends RenderProxyBox {
  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    ReplayMaskRegistry.instance.register(this);
  }

  @override
  void detach() {
    ReplayMaskRegistry.instance.unregister(this);
    super.detach();
  }
}
