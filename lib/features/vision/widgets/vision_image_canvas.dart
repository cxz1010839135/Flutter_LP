import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../vision_roi.dart';
import '../vision_step_model.dart';

/// 视觉图像画布：显示当前帧 + 框选 ROI（拖完即确认）+
/// 滚轮以光标为中心缩放 + 回归原始比例 + 执行结果叠加绘制。
///
/// 所有 ROI/结果都在图像像素坐标系，画布内部统一做 显示 = 图像×scale + offset 变换。
///
/// 框选交互（简化）：
/// - 模板框：按住左键拖出矩形 → 松开鼠标确认（<8px 丢弃）
/// - 卡尺线（rect2）：按住左键拖出卡尺区域 → 松开确认（旋转/带宽在
///   「选择」模式拖手柄调整）
/// - 找圆：在圆心按住左键拖出半径 → 松开确认（半径<1 丢弃）
/// 绘制过程 ESC/右键 取消；确认后自动生成对应步骤；
/// 「选择」模式可拖动平移、拖手柄旋转/改尺寸/改半径。
class VisionImageCanvas extends StatefulWidget {
  const VisionImageCanvas({super.key, required this.model, this.image});

  final VisionStepModel model;
  final ui.Image? image;

  @override
  State<VisionImageCanvas> createState() => _VisionImageCanvasState();
}

/// 绘制状态机（拖完即确认：拖出 → 松开确认/丢弃）。
enum _Phase {
  idle,
  rectSize, // 模板框：拖出大小
  r2Size, // 卡尺线：拖出尺寸（轴对齐）
  cirRadius, // 找圆：按住从圆心拖出半径
}

class _VisionImageCanvasState extends State<VisionImageCanvas> {
  double _scale = 1;
  Offset _offset = Offset.zero;
  Size _canvasSize = Size.zero;
  ui.Image? _fittedImage;
  Size _fittedSize = Size.zero;
  final FocusNode _focus = FocusNode();

  // 选择模式拖拽
  Offset? _panLast; // widget 坐标（平移基准）
  Offset? _downWidgetPos; // 左键按下位置（判定 click）
  bool _dragMoved = false;
  VisionRoiShape? _dragRoi;
  int _dragHandle = -1;

  // 绘制状态机
  VisionRoiShape? _draft;
  _Phase _phase = _Phase.idle;
  Offset _draftStart = Offset.zero; // 拖出起点（图像坐标）
  Offset _lastImg = Offset.zero; // 上一次图像坐标（平移/旋转基准）

  VisionRoiShape? get _selectedRoi => widget.model.selectedStep?.roi;

  bool get _drawing => _phase != _Phase.idle;

  VisionRoiType get _drawType => switch (widget.model.toolMode) {
    VisionToolMode.rect => VisionRoiType.rect,
    VisionToolMode.rect2 => VisionRoiType.rect2,
    VisionToolMode.circle => VisionRoiType.circle,
    VisionToolMode.select => VisionRoiType.rect,
  };

  // ---------- 视图 ----------

  void _fitImage(Size size) {
    final img = widget.image;
    if (img == null || size.isEmpty) return;
    if (identical(_fittedImage, img) && _fittedSize == size) return;
    _fitImageNow(img, size);
    _fittedImage = img;
    _fittedSize = size;
  }

  void _fitImageNow(ui.Image img, Size size) {
    final s = math.min(size.width / img.width, size.height / img.height);
    _scale = s;
    _offset = Offset(
      (size.width - img.width * s) / 2,
      (size.height - img.height * s) / 2,
    );
  }

  /// 回归原始比例（对齐 dscam resetView：整幅图适配居中）。
  void _resetView() {
    final img = widget.image;
    if (img == null || _canvasSize.isEmpty) return;
    setState(() => _fitImageNow(img, _canvasSize));
  }

  Offset _toImage(Offset widgetPos) => (widgetPos - _offset) / _scale;

  Offset _toWidget(Offset imagePos) => imagePos * _scale + _offset;

  /// 钳制到图像矩形内：ROI 不允许框出原图范围（返回参数严格按图像像素）。
  Offset _clampImg(Offset p) {
    final img = widget.image;
    if (img == null) return p;
    return Offset(
      p.dx.clamp(0.0, img.width.toDouble()),
      p.dy.clamp(0.0, img.height.toDouble()),
    );
  }

  /// 圆心到四边的最小距离（圆完全在图内时的最大半径）。
  double _maxRadius(Offset c) {
    final img = widget.image;
    if (img == null) return double.infinity;
    return math.min(
      math.min(c.dx, img.width - c.dx),
      math.min(c.dy, img.height - c.dy),
    );
  }

  void _zoom(Offset cursor, double factor) {
    final newScale = (_scale * factor).clamp(0.05, 20.0);
    if (newScale == _scale) return;
    setState(() {
      _offset = cursor - (cursor - _offset) * (newScale / _scale);
      _scale = newScale;
    });
  }

  // ---------- 鼠标事件 ----------

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent) {
      final factor = event.scrollDelta.dy < 0 ? 1.1 : 1 / 1.1;
      _zoom(event.localPosition, factor);
    }
  }

  void _onPointerDown(PointerDownEvent e) {
    _focus.requestFocus();
    if (widget.image == null) return;
    if ((e.buttons & kSecondaryMouseButton) != 0) {
      _onRightButton();
      return;
    }
    if ((e.buttons & kPrimaryMouseButton) == 0) return;

    final imgPos = _toImage(e.localPosition);
    _downWidgetPos = e.localPosition;
    _dragMoved = false;
    _panLast = e.localPosition;
    _lastImg = imgPos;

    if (widget.model.toolMode == VisionToolMode.select && !_drawing) {
      // 选择模式：手柄 > ROI > 平移
      final sel = _selectedRoi;
      if (sel != null) {
        final handles = sel.handles();
        for (var i = 0; i < handles.length; i++) {
          if ((_toWidget(handles[i]) - e.localPosition).distance <= 8) {
            _dragRoi = sel;
            _dragHandle = i;
            return;
          }
        }
      }
      for (final step in widget.model.steps.reversed) {
        final roi = step.roi;
        if (roi != null && roi.contains(imgPos)) {
          _dragRoi = roi;
          widget.model.select(step.id);
          return;
        }
      }
      // 空白处：平移画布
      return;
    }
    _onDrawLeftDown(imgPos);
    setState(() {});
  }

  /// 绘制模式下左键按下（开始拖出）。起点钳制在图像内。
  void _onDrawLeftDown(Offset imgPos) {
    final p = _clampImg(imgPos);
    _draftStart = p;
    _draft = _newDraft(p);
    _phase = switch (widget.model.toolMode) {
      VisionToolMode.rect => _Phase.rectSize,
      VisionToolMode.rect2 => _Phase.r2Size,
      VisionToolMode.circle => _Phase.cirRadius,
      _ => _Phase.idle,
    };
  }

  VisionRoiShape _newDraft(Offset imgPos) => switch (_drawType) {
    VisionRoiType.rect => VisionRoiShape(
      id: 'draft',
      type: VisionRoiType.rect,
      p1: imgPos,
      p2: imgPos,
    ),
    VisionRoiType.rect2 => VisionRoiShape(
      id: 'draft',
      type: VisionRoiType.rect2,
      p1: imgPos,
      phi: 0,
      len1: 0,
      len2: 0,
    ),
    VisionRoiType.circle => VisionRoiShape(
      id: 'draft',
      type: VisionRoiType.circle,
      p1: imgPos,
      len1: 0,
    ),
  };

  void _onPointerMove(PointerMoveEvent e) {
    final imgPos = _toImage(e.localPosition);
    if (_downWidgetPos != null &&
        (e.localPosition - _downWidgetPos!).distance > 3) {
      _dragMoved = true;
    }

    if (widget.model.toolMode == VisionToolMode.select && !_drawing) {
      if (_dragHandle >= 0 && _dragRoi != null) {
        var v = _clampImg(imgPos);
        if (_dragRoi!.type == VisionRoiType.circle) {
          // 圆：半径限制到圆完全在图像内
          final c = _dragRoi!.p1;
          final maxR = _maxRadius(c);
          final dist = (v - c).distance;
          if (maxR >= 1 && dist > maxR) v = c + (v - c) * (maxR / dist);
        }
        _dragRoi!.setHandle(_dragHandle, v);
        widget.model.notifyChanged();
      } else if (_dragRoi != null) {
        _translateRoi(_dragRoi!, imgPos - _lastImg);
        widget.model.notifyChanged();
      } else if (_panLast != null) {
        setState(() {
          _offset += e.localPosition - _panLast!;
          _panLast = e.localPosition;
        });
        return;
      }
      _lastImg = imgPos;
      return;
    }

    switch (_phase) {
      case _Phase.rectSize:
        _draft?.p2 = _clampImg(imgPos);
      case _Phase.r2Size:
        // 轴对齐拖出（钳制在图像内）：中心=两点中点，
        // len1=|dx|/2（列半宽），len2=|dy|/2（行半高）
        final s = _draftStart;
        final p = _clampImg(imgPos);
        _draft
          ?..p1 = Offset((s.dx + p.dx) / 2, (s.dy + p.dy) / 2)
          ..phi = 0
          ..len1 = (p.dx - s.dx).abs() / 2
          ..len2 = (p.dy - s.dy).abs() / 2;
      case _Phase.cirRadius:
        final d = _draft;
        if (d != null) {
          d.len1 = math.min((imgPos - d.p1).distance, _maxRadius(d.p1));
        }
      case _Phase.idle:
        break;
    }
    _lastImg = imgPos;
    setState(() {});
  }

  void _onPointerUp(PointerUpEvent e) {
    final imgPos = _toImage(e.localPosition);
    final wasClick = !_dragMoved && _downWidgetPos != null;

    if (widget.model.toolMode == VisionToolMode.select && !_drawing) {
      if (wasClick && _dragHandle < 0 && _dragRoi == null) {
        // 点击选择
        for (final step in widget.model.steps.reversed) {
          final roi = step.roi;
          if (roi != null && roi.contains(imgPos)) {
            widget.model.select(step.id);
            break;
          }
        }
      }
      _resetDragState();
      setState(() {});
      return;
    }

    switch (_phase) {
      case _Phase.rectSize:
        if ((_draft?.bounds.size.longestSide ?? 0) >= 8) {
          _confirmDraft();
        } else {
          _cancelDraft();
        }
      case _Phase.r2Size:
        final d = _draft;
        if (d != null && d.len1 >= 1 && d.len2 >= 1) {
          _confirmDraft();
        } else {
          _cancelDraft();
        }
      case _Phase.cirRadius:
        final d = _draft;
        if (d != null && d.len1 >= 1) {
          _confirmDraft();
        } else {
          _cancelDraft();
        }
      case _Phase.idle:
        break;
    }
    _resetDragState();
    setState(() {});
  }

  void _onPointerCancel(PointerCancelEvent e) {
    _resetDragState();
    setState(() {});
  }

  void _resetDragState() {
    _panLast = null;
    _downWidgetPos = null;
    _dragMoved = false;
    _dragRoi = null;
    _dragHandle = -1;
  }

  /// 右键：绘制中取消草稿（确认由左键松开完成）。
  void _onRightButton() {
    if (!_drawing) return;
    _cancelDraft();
    setState(() {});
  }

  /// 右键确认完成 → 生成步骤并回到选择模式。确认前兜底钳制到图像内。
  void _confirmDraft() {
    final draft = _draft;
    _draft = null;
    _phase = _Phase.idle;
    if (draft != null) {
      switch (draft.type) {
        case VisionRoiType.rect:
          draft.p1 = _clampImg(draft.p1);
          draft.p2 = _clampImg(draft.p2);
        case VisionRoiType.rect2 || VisionRoiType.circle:
          draft.p1 = _clampImg(draft.p1);
      }
      widget.model.addStepFromRoi(widget.model.toolMode, draft);
      widget.model.setTool(VisionToolMode.select);
    }
  }

  void _cancelDraft() {
    _draft = null;
    _phase = _Phase.idle;
  }

  void _onKey(KeyEvent e) {
    if (e is KeyDownEvent &&
        e.logicalKey == LogicalKeyboardKey.escape &&
        _drawing) {
      _cancelDraft();
      setState(() {});
    }
  }

  void _translateRoi(VisionRoiShape roi, Offset delta) {
    switch (roi.type) {
      case VisionRoiType.rect:
        roi.p1 = _clampImg(roi.p1 + delta);
        roi.p2 = _clampImg(roi.p2 + delta);
      case VisionRoiType.rect2:
        roi.p1 = _clampImg(roi.p1 + delta);
      case VisionRoiType.circle:
        roi.p1 = _clampImg(roi.p1 + delta);
        final maxR = _maxRadius(roi.p1);
        if (roi.len1 > maxR) roi.len1 = math.max(0.0, maxR);
    }
  }

  // ---------- UI ----------

  (String, List<String>, int) _stepHints() {
    switch (_phase) {
      case _Phase.rectSize:
        return ('模板框', const ['按住左键拖出矩形大小，松开鼠标确认'], 0);
      case _Phase.r2Size:
        return ('卡尺线（找直线）', const ['按住左键拖出卡尺区域，松开确认；角度/带宽在「选择」模式拖手柄调整'], 0);
      case _Phase.cirRadius:
        return ('找圆', const ['按住左键从圆心拖出半径，松开鼠标确认'], 0);
      case _Phase.idle:
        return ('', const [], -1);
    }
  }

  Widget _buildStepPanel() {
    final (title, hints, active) = _stepHints();
    final rows = <Widget>[];
    for (var i = 0; i < hints.length; i++) {
      final color = i < active
          ? const Color(0xFF4CD964)
          : (i == active ? const Color(0xFFFFC94D) : Colors.white54);
      rows.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 1),
          child: Text(
            '${i + 1}. ${hints[i]}',
            style: TextStyle(
              fontSize: 12,
              color: color,
              fontWeight: i == active ? FontWeight.w700 : FontWeight.w400,
            ),
          ),
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 2),
          ...rows,
        ],
      ),
    );
  }

  Widget _buildResetButton() {
    return Padding(
      padding: const EdgeInsets.only(top: 6, right: 6),
      child: IconButton(
        tooltip: '回归原始比例',
        onPressed: _resetView,
        icon: const Icon(Icons.fit_screen, size: 22),
        style: IconButton.styleFrom(
          backgroundColor: Colors.black.withValues(alpha: 0.55),
          foregroundColor: Colors.white,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return KeyboardListener(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Listener(
        onPointerSignal: _onPointerSignal,
        onPointerDown: _onPointerDown,
        onPointerMove: _onPointerMove,
        onPointerUp: _onPointerUp,
        onPointerCancel: _onPointerCancel,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final size = Size(constraints.maxWidth, constraints.maxHeight);
            _canvasSize = size;
            _fitImage(size);
            return ClipRect(
              child: Stack(
                children: [
                  ListenableBuilder(
                    listenable: widget.model,
                    builder: (context, _) => CustomPaint(
                      size: size,
                      painter: _CanvasPainter(
                        image: widget.image,
                        model: widget.model,
                        scale: _scale,
                        offset: _offset,
                        draft: _draft,
                      ),
                    ),
                  ),
                  if (_drawing)
                    Positioned(left: 10, top: 10, child: _buildStepPanel()),
                  if (widget.image != null)
                    Positioned(right: 0, top: 0, child: _buildResetButton()),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }
}

class _CanvasPainter extends CustomPainter {
  _CanvasPainter({
    required this.image,
    required this.model,
    required this.scale,
    required this.offset,
    this.draft,
  });

  final ui.Image? image;
  final VisionStepModel model;
  final double scale;
  final Offset offset;
  final VisionRoiShape? draft;

  static const _roiColor = Color(0xFFFFC94D);
  static const _selColor = Color(0xFF37B7FF);
  static const _resultColor = Color(0xFF4CD964);
  static const _errColor = Color(0xFFFF5A5A);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    canvas.scale(scale);

    final img = image;
    if (img != null) {
      canvas.drawImageRect(
        img,
        Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
        Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
        Paint()..filterQuality = FilterQuality.low,
      );
    }

    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5 / scale;

    // 各步骤 ROI：选中步骤时只显示当前步骤（其余模板线/卡尺线等隐藏），
    // 未选中任何步骤时显示全部
    final selId = model.selectedStepId;
    final visibleSteps = selId == null
        ? model.steps
        : model.steps.where((s) => s.id == selId);
    for (final step in visibleSteps) {
      final roi = step.roi;
      if (roi == null) continue;
      final selected = step.id == model.selectedStepId;
      final hasErr = step.result.error != null;
      final color = hasErr ? _errColor : (selected ? _selColor : _roiColor);
      _drawRoi(canvas, roi, stroke..color = color, selected && !hasErr);
    }

    // 结果叠加（同样只显示当前选中步骤）
    _drawResults(canvas, stroke..color = _resultColor, onlyStepId: selId);

    // 草稿
    final dr = draft;
    if (dr != null) {
      _drawRoi(canvas, dr, stroke..color = _selColor, false);
    }

    canvas.restore();
  }

  void _drawRoi(
    Canvas canvas,
    VisionRoiShape roi,
    Paint stroke,
    bool selected,
  ) {
    switch (roi.type) {
      case VisionRoiType.rect:
        canvas.drawRect(roi.bounds, stroke);
      case VisionRoiType.rect2:
        // 四边形描边（颜色随选中态）+ 主轴中心线（卡尺示意，对齐 dscam）：
        // 黄色主轴线带箭头、中心十字圆标 ⊕、参数文字直接标在画布上。
        final cs = roi.rect2Corners();
        final path = Path()
          ..moveTo(cs[0].dx, cs[0].dy)
          ..lineTo(cs[1].dx, cs[1].dy)
          ..lineTo(cs[2].dx, cs[2].dy)
          ..lineTo(cs[3].dx, cs[3].dy)
          ..close();
        canvas.drawPath(path, stroke);
        if (roi.len1 > 0) {
          final axisPaint = Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5 / scale
            ..color = _roiColor;
          final (a, b) = roi.rect2AxisSegment;
          canvas.drawLine(a, b, axisPaint);
          // 箭头：主轴正向端（b 端，对齐 dscam 实拍 phi=-27.85 时箭头在右下端）
          // 实心三角、两翼向后张开（旧实现翼前伸，视觉上永远反向）
          final ang = math.atan2(b.dy - a.dy, b.dx - a.dx);
          final wing = 8 / scale;
          final head = Path()
            ..moveTo(b.dx, b.dy)
            ..lineTo(
              b.dx - wing * math.cos(ang + 0.46),
              b.dy - wing * math.sin(ang + 0.46),
            )
            ..lineTo(
              b.dx - wing * math.cos(ang - 0.46),
              b.dy - wing * math.sin(ang - 0.46),
            )
            ..close();
          canvas.drawPath(head, Paint()..color = _roiColor);
          // 中心 ⊕（圆 + 超出圆外的十字线）
          final c = roi.p1;
          canvas.drawCircle(c, 5 / scale, axisPaint);
          final tick = 8 / scale;
          canvas.drawLine(c - Offset(tick, 0), c + Offset(tick, 0), axisPaint);
          canvas.drawLine(c - Offset(0, tick), c + Offset(0, tick), axisPaint);
          // 参数文字（中心右下方，字号按 1/scale 保持屏幕恒定）
          final tp = TextPainter(
            text: TextSpan(
              text:
                  'row=${c.dy.toStringAsFixed(1)} '
                  'col=${c.dx.toStringAsFixed(1)} '
                  'phi=${roi.phi.toStringAsFixed(2)}deg '
                  'L1=${roi.len1.toStringAsFixed(1)} '
                  'L2=${roi.len2.toStringAsFixed(1)}',
              style: TextStyle(
                color: _roiColor,
                fontSize: 15 / scale,
                fontWeight: FontWeight.w600,
              ),
            ),
            textDirection: TextDirection.ltr,
          )..layout();
          tp.paint(canvas, c + Offset(8 / scale, 8 / scale));
        }
      case VisionRoiType.circle:
        canvas.drawCircle(roi.p1, math.max(1.0, roi.len1), stroke);
        // 中心十字
        final c = roi.p1;
        final tick = 5.0 / scale;
        final tickPaint = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1 / scale
          ..color = stroke.color;
        canvas.drawLine(c - Offset(tick, 0), c + Offset(tick, 0), tickPaint);
        canvas.drawLine(c - Offset(0, tick), c + Offset(0, tick), tickPaint);
    }
    if (selected) {
      final hs = Paint()..color = _selColor;
      final hsSize = 6 / scale;
      for (final h in roi.handles()) {
        canvas.drawRect(
          Rect.fromCenter(center: h, width: hsSize, height: hsSize),
          hs,
        );
      }
    }
  }

  void _drawResults(Canvas canvas, Paint stroke, {Object? onlyStepId}) {
    final targetPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5 / scale
      ..color = const Color(0xFFFF8080); // dscam Scalar(0,128,255) BGR→RGB 橙色
    for (final step in model.steps) {
      if (onlyStepId != null && step.id != onlyStepId) continue;
      final r = step.result;
      if (r.error != null) continue;
      for (final m in r.matches) {
        final p = Offset(m.col, m.row);
        const cross = 12.0;
        canvas.drawLine(p - Offset(cross, 0), p + Offset(cross, 0), stroke);
        canvas.drawLine(p - Offset(0, cross), p + Offset(0, cross), stroke);
        canvas.drawCircle(p, 6, stroke);
        // 角度方向线（phi 语义：0°→+col 方向，正角度向 row 减小方向）
        final rad = m.angle * math.pi / 180;
        final dir = Offset(math.cos(rad), -math.sin(rad));
        canvas.drawLine(p, p + dir * 40, stroke);
      }
      for (final line in r.lines) {
        canvas.drawLine(
          Offset(line.colBegin, line.rowBegin),
          Offset(line.colEnd, line.rowEnd),
          stroke,
        );
      }
      for (final circle in r.circles) {
        final c = Offset(circle.col, circle.row);
        canvas.drawCircle(c, math.max(1.0, circle.radius), stroke);
        canvas.drawLine(
          c - const Offset(10, 0),
          c + const Offset(10, 0),
          stroke,
        );
        canvas.drawLine(
          c - const Offset(0, 10),
          c + const Offset(0, 10),
          stroke,
        );
      }
      // 输出步骤 global_rcan：圆 + 方向箭头（对齐 dscam arrowedLine：
      // 箭头指向 (col + 100·sin(a°), row + 100·cos(a°))，即 0° 朝 +row）
      for (final t in r.rcan) {
        if (t.length < 4) continue;
        final c = Offset(t[1], t[0]);
        final a = t[2] * math.pi / 180;
        final tip = Offset(c.dx + 100 * math.sin(a), c.dy + 100 * math.cos(a));
        canvas.drawCircle(c, 10, targetPaint);
        canvas.drawLine(c, tip, targetPaint);
        // 实心三角箭头（两翼向后张开，对齐 dscam arrowedLine；旧翼前伸显反向）
        final wing = 12.0;
        final ang = math.atan2(tip.dy - c.dy, tip.dx - c.dx);
        final head = Path()
          ..moveTo(tip.dx, tip.dy)
          ..lineTo(
            tip.dx - wing * math.cos(ang + 0.46),
            tip.dy - wing * math.sin(ang + 0.46),
          )
          ..lineTo(
            tip.dx - wing * math.cos(ang - 0.46),
            tip.dy - wing * math.sin(ang - 0.46),
          )
          ..close();
        canvas.drawPath(head, Paint()..color = targetPaint.color);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _CanvasPainter old) =>
      old.image != image ||
      old.model != model ||
      old.scale != scale ||
      old.offset != offset ||
      old.draft != draft;
}
