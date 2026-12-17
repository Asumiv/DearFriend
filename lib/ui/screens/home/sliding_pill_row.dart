import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

class _SlidingPillParentData extends ContainerBoxParentData<RenderBox> {}

/// Lays out a horizontal row of tab widgets with child 0 acting as a sliding
/// background pill interpolated directly across the measured tab bounds in a
/// single layout pass (no post-frame jump, and smooth mid-flight retargeting).
class SlidingPillRow extends MultiChildRenderObjectWidget {
  const SlidingPillRow({
    super.key,
    required this.fromIndex,
    required this.toIndex,
    required this.progress,
    required this.transitionId,
    this.spacing = 4,
    this.expandItems = false,
    required super.children,
  });

  final int fromIndex;
  final int toIndex;
  final double progress;
  final int transitionId;
  final double spacing;
  final bool expandItems;

  @override
  RenderSlidingPillRow createRenderObject(BuildContext context) {
    return RenderSlidingPillRow(
      fromIndex: fromIndex,
      toIndex: toIndex,
      progress: progress,
      transitionId: transitionId,
      spacing: spacing,
      expandItems: expandItems,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    RenderSlidingPillRow renderObject,
  ) {
    renderObject.updateConfig(
      fromIndex: fromIndex,
      toIndex: toIndex,
      progress: progress,
      transitionId: transitionId,
      spacing: spacing,
      expandItems: expandItems,
    );
  }
}

class RenderSlidingPillRow extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _SlidingPillParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _SlidingPillParentData> {
  RenderSlidingPillRow({
    required this._fromIndex,
    required this._toIndex,
    required this._progress,
    required this._transitionId,
    required this._spacing,
    required this._expandItems,
  });

  int _fromIndex;
  int _toIndex;
  double _progress;
  int _transitionId;
  double _spacing;
  bool _expandItems;

  Rect? _currentPillRect;
  Rect? _interruptedStartRect;

  void updateConfig({
    required int fromIndex,
    required int toIndex,
    required double progress,
    required int transitionId,
    required double spacing,
    required bool expandItems,
  }) {
    var needsLayout = false;
    if (transitionId != _transitionId) {
      _interruptedStartRect =
          (_progress < 1.0 && _currentPillRect != null) ? _currentPillRect : null;
      _transitionId = transitionId;
      needsLayout = true;
    }
    if (fromIndex != _fromIndex) {
      _fromIndex = fromIndex;
      needsLayout = true;
    }
    if (toIndex != _toIndex) {
      _toIndex = toIndex;
      needsLayout = true;
    }
    if (progress != _progress) {
      _progress = progress;
      if (_progress >= 1.0) {
        _interruptedStartRect = null;
      }
      needsLayout = true;
    }
    if (spacing != _spacing) {
      _spacing = spacing;
      needsLayout = true;
    }
    if (expandItems != _expandItems) {
      _expandItems = expandItems;
      needsLayout = true;
    }
    if (needsLayout) {
      markNeedsLayout();
    }
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _SlidingPillParentData) {
      child.parentData = _SlidingPillParentData();
    }
  }

  List<RenderBox> _collectTabs() {
    final pill = firstChild;
    if (pill == null) return const [];
    final tabs = <RenderBox>[];
    var child = childAfter(pill);
    while (child != null) {
      tabs.add(child);
      child = childAfter(child);
    }
    return tabs;
  }

  @override
  double computeMinIntrinsicWidth(double height) {
    final tabs = _collectTabs();
    if (tabs.isEmpty) return 0;
    var total = _spacing * (tabs.length - 1);
    for (final tab in tabs) {
      total += tab.getMinIntrinsicWidth(height);
    }
    return total;
  }

  @override
  double computeMaxIntrinsicWidth(double height) {
    final tabs = _collectTabs();
    if (tabs.isEmpty) return 0;
    var total = _spacing * (tabs.length - 1);
    for (final tab in tabs) {
      total += tab.getMaxIntrinsicWidth(height);
    }
    return total;
  }

  @override
  double computeMinIntrinsicHeight(double width) {
    final tabs = _collectTabs();
    double maxH = 0;
    for (final tab in tabs) {
      final h = tab.getMinIntrinsicHeight(width);
      if (h > maxH) maxH = h;
    }
    return maxH;
  }

  @override
  double computeMaxIntrinsicHeight(double width) {
    final tabs = _collectTabs();
    double maxH = 0;
    for (final tab in tabs) {
      final h = tab.getMaxIntrinsicHeight(width);
      if (h > maxH) maxH = h;
    }
    return maxH;
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) {
    for (final tab in _collectTabs()) {
      final result = tab.getDistanceToActualBaseline(baseline);
      if (result != null) {
        final pd = tab.parentData! as _SlidingPillParentData;
        return result + pd.offset.dy;
      }
    }
    return null;
  }

  @override
  void performLayout() {
    final pill = firstChild;
    if (pill == null) {
      size = constraints.smallest;
      return;
    }

    final tabs = _collectTabs();
    if (tabs.isEmpty) {
      pill.layout(BoxConstraints.tight(Size.zero));
      size = constraints.smallest;
      return;
    }

    final tabCount = tabs.length;
    final totalSpacing = _spacing * (tabCount - 1);
    final tabRects = <Rect>[];
    double x = 0;
    double maxHeight = 0;

    if (_expandItems && constraints.hasBoundedWidth) {
      final itemWidth = ((constraints.maxWidth - totalSpacing) / tabCount)
          .clamp(0.0, double.infinity);
      final itemConstraints = BoxConstraints(
        minWidth: itemWidth,
        maxWidth: itemWidth,
        minHeight: constraints.minHeight,
        maxHeight: constraints.maxHeight,
      );
      for (final tab in tabs) {
        tab.layout(itemConstraints, parentUsesSize: true);
        if (tab.size.height > maxHeight) maxHeight = tab.size.height;
      }
      final rowHeight = constraints.constrainHeight(maxHeight);
      for (var i = 0; i < tabCount; i++) {
        final tab = tabs[i];
        final y = (rowHeight - tab.size.height) / 2;
        (tab.parentData! as _SlidingPillParentData).offset = Offset(x, y);
        tabRects.add(Rect.fromLTWH(x, y, tab.size.width, tab.size.height));
        x += tab.size.width + (i < tabCount - 1 ? _spacing : 0);
      }
      size = constraints.constrain(Size(constraints.maxWidth, rowHeight));
    } else {
      final loose = constraints.loosen();
      for (final tab in tabs) {
        tab.layout(loose, parentUsesSize: true);
        if (tab.size.height > maxHeight) maxHeight = tab.size.height;
      }
      final rowHeight = constraints.constrainHeight(maxHeight);
      for (var i = 0; i < tabCount; i++) {
        final tab = tabs[i];
        final y = (rowHeight - tab.size.height) / 2;
        (tab.parentData! as _SlidingPillParentData).offset = Offset(x, y);
        tabRects.add(Rect.fromLTWH(x, y, tab.size.width, tab.size.height));
        x += tab.size.width + (i < tabCount - 1 ? _spacing : 0);
      }
      size = constraints.constrain(Size(x, rowHeight));
    }

    final safeFrom = _fromIndex.clamp(0, tabCount - 1);
    final safeTo = _toIndex.clamp(0, tabCount - 1);
    final targetRect = tabRects[safeTo];
    final sourceRect = _interruptedStartRect ?? tabRects[safeFrom];
    final pillRect = _progress >= 1.0
        ? targetRect
        : Rect.lerp(sourceRect, targetRect, _progress)!;

    _currentPillRect = pillRect;
    pill.layout(BoxConstraints.tight(pillRect.size));
    (pill.parentData! as _SlidingPillParentData).offset = pillRect.topLeft;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    defaultPaint(context, offset);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    return defaultHitTestChildren(result, position: position);
  }
}
