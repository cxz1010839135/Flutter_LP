import 'dart:math' as math;
import 'dart:ui';

/// ROI 类型（对齐 dscam 框选 ROI）：
/// - rect  普通矩形（模板查找区，模板匹配）
/// - rect2 带角度矩形（卡尺区域，找直线，对应 dscam rect2ROI{row,col,phi,len1,len2}）
/// - circle 圆（找圆）
enum VisionRoiType { rect, rect2, circle }

/// 画布工具模式。
enum VisionToolMode { select, rect, rect2, circle }

/// 一个 ROI 形状。
///
/// 坐标一律使用【图像像素坐标系】（原图原始像素坐标，y=row、x=col），
/// 显示时的缩放/平移由画布层负责换算，本类不关心显示状态。
/// 字段布局（对齐 dscam）：
/// - rect:   p1/p2 = 包围盒两个对角点
/// - rect2:  p1 = 中心点；phi = 主轴角度（deg，与 dscam phi=atan2(-dr,dc)
///           同义，0=列方向水平向右，正角度向行减小方向旋转）；
///           len1 = 主轴半长；len2 = 次轴半长
/// - circle: p1 = 圆心；len1 = 半径
class VisionRoiShape {
  VisionRoiShape({
    required this.id,
    required this.type,
    this.p1 = Offset.zero,
    this.p2 = Offset.zero,
    this.phi = 0,
    this.len1 = 0,
    this.len2 = 0,
  });

  final String id;
  final VisionRoiType type;

  /// rect: 对角点1 / rect2: 中心 / circle: 圆心
  Offset p1;

  /// rect: 对角点2 / rect2/circle: 未使用
  Offset p2;

  /// rect2 主轴角度（度），语义同 dscam rect2ROI.phi
  double phi;

  /// rect2 主轴半长 / circle 半径
  double len1;

  /// rect2 次轴半长
  double len2;

  Rect get bounds => Rect.fromPoints(p1, p2);

  Offset get center => switch (type) {
        VisionRoiType.rect => bounds.center,
        _ => p1,
      };

  /// phi 的弧度值
  double get phiRad => phi * math.pi / 180.0;

  /// rect2 主轴方向（屏幕坐标；phi 定义同 dscam atan2(-dr,dc)）
  Offset get axisDir => Offset(math.cos(phiRad), -math.sin(phiRad));

  /// rect2 次轴方向（垂直于主轴）
  Offset get axisPerp => Offset(math.sin(phiRad), math.cos(phiRad));

  /// rect2 四个角点
  List<Offset> rect2Corners() {
    final c = p1;
    final du = axisDir * len1;
    final dv = axisPerp * len2;
    return [
      c - du - dv,
      c + du - dv,
      c + du + dv,
      c - du + dv,
    ];
  }

  /// rect2 外接包围盒（轴对齐，用于裁剪取图）
  Rect get rect2Bounds {
    final cs = rect2Corners();
    var left = cs.first.dx;
    var top = cs.first.dy;
    var right = left;
    var bottom = top;
    for (final p in cs.skip(1)) {
      left = math.min(left, p.dx);
      top = math.min(top, p.dy);
      right = math.max(right, p.dx);
      bottom = math.max(bottom, p.dy);
    }
    return Rect.fromLTRB(left, top, right, bottom);
  }

  /// rect2 主轴线段（卡尺中心线，用于绘制）
  (Offset, Offset) get rect2AxisSegment {
    final du = axisDir * len1;
    return (p1 - du, p1 + du);
  }

  /// 点命中（含 slack 容差，图像坐标）
  bool contains(Offset point, [double slack = 6]) {
    switch (type) {
      case VisionRoiType.rect:
        return bounds.inflate(slack).contains(point);
      case VisionRoiType.rect2:
        final d = point - p1;
        final u = d.dx * axisDir.dx + d.dy * axisDir.dy;
        final v = d.dx * axisPerp.dx + d.dy * axisPerp.dy;
        return u.abs() <= len1 + slack && v.abs() <= len2 + slack;
      case VisionRoiType.circle:
        return (point - p1).distance <= len1 + slack;
    }
  }

  /// 点到 rect2 主轴线段的距离（辅助：判断点是否近似落在中心线上）
  double distanceToAxisSegment(Offset point) {
    if (type != VisionRoiType.rect2) return double.infinity;
    final (a, b) = rect2AxisSegment;
    final dir = b - a;
    final len2sq = dir.distanceSquared;
    if (len2sq < 1) return (point - a).distance;
    var t = ((point - a).dx * dir.dx + (point.dy - a.dy) * dir.dy) / len2sq;
    t = t.clamp(0.0, 1.0);
    final proj = a + dir * t;
    return (point - proj).distance;
  }

  /// 编辑手柄（图像坐标）：
  /// - rect:   4 个角点
  /// - rect2:  [0] 主轴末端（拖动=旋转+改 len1） [1] 次轴末端（拖动=改 len2）
  /// - circle: [0] 半径端点（拖动=改半径）
  List<Offset> handles() {
    switch (type) {
      case VisionRoiType.rect:
        final r = bounds;
        return [r.topLeft, r.topRight, r.bottomLeft, r.bottomRight];
      case VisionRoiType.rect2:
        return [p1 + axisDir * len1, p1 + axisPerp * len2];
      case VisionRoiType.circle:
        return [p1 + Offset(len1, 0)];
    }
  }

  void setHandle(int index, Offset value) {
    switch (type) {
      case VisionRoiType.rect:
        switch (index) {
          case 0:
            p1 = value;
          case 1:
            p1 = Offset(value.dx, p1.dy);
            p2 = Offset(p2.dx, value.dy);
          case 2:
            p1 = Offset(value.dx, p1.dy);
            p2 = Offset(p2.dx, value.dy);
          case 3:
            p2 = value;
        }
        // 规范化：保证 bounds 方向一致
        final r = Rect.fromPoints(p1, p2);
        p1 = r.topLeft;
        p2 = r.bottomRight;
      case VisionRoiType.rect2:
        final d = value - p1;
        if (index == 0) {
          len1 = d.distance;
          if (d.distance > 0.5) {
            // phi 语义同 dscam：atan2(-dr, dc)
            phi = _normDeg(math.atan2(-d.dy, d.dx) * 180.0 / math.pi);
          }
        } else {
          len2 = d.distance;
        }
      case VisionRoiType.circle:
        if (index == 0) {
          len1 = (value - p1).distance;
        }
    }
  }

  static double _normDeg(double deg) {
    var d = deg % 360.0;
    if (d > 180.0) d -= 360.0;
    if (d < -180.0) d += 360.0;
    return d;
  }

  Map<String, Object> toJson() => <String, Object>{
        'id': id,
        'type': type.name,
        'p1': <double>[p1.dx, p1.dy],
        'p2': <double>[p2.dx, p2.dy],
        'phi': phi,
        'len1': len1,
        'len2': len2,
      };

  static VisionRoiShape fromJson(Map<String, Object?> json) {
    final p1 = List<double>.from(json['p1']! as List);
    final p2 = List<double>.from(json['p2']! as List);
    return VisionRoiShape(
      id: json['id']! as String,
      type: VisionRoiType.values.byName(json['type']! as String),
      p1: Offset(p1[0], p1[1]),
      p2: Offset(p2[0], p2[1]),
      phi: (json['phi'] as num?)?.toDouble() ?? 0,
      len1: (json['len1'] as num?)?.toDouble() ?? 0,
      len2: (json['len2'] as num?)?.toDouble() ?? 0,
    );
  }
}
