import 'dart:math' as math;
import 'dart:ui';

/// 标定/世界坐标换算与纯数学拟合（模仿 dscam auto_scan::rowcolaglToWorld /
/// CoordinateRotation / findline / findcircle 的拟合部分，无 OpenCV 依赖，可单测）。
class VisionWorldPoint {
  const VisionWorldPoint(this.x, this.y, this.a);

  /// 世界坐标 mm
  final double x;
  final double y;

  /// 世界角度 deg（已归一到 ±180）
  final double a;
}

/// 坐标系旋转变换（对齐 dscam CoordinateRotation）。
({double x, double y}) coordinateRotation(double x1, double y1, double thetaDeg) {
  final rad = thetaDeg * math.pi / 180.0;
  final cosVal = math.cos(rad);
  final sinVal = math.sin(rad);
  return (x: x1 * cosVal - y1 * sinVal, y: x1 * sinVal + y1 * cosVal);
}

/// 相机像素坐标(row,col) + 角度 → 世界坐标。
///
/// 对齐 dscam `rowcolaglToWorld`（像素比方式）：
///   x1 = -(0.5*imageWid - col) * camPixelMm
///   y1 =  (0.5*imageHei - row) * camPixelMm
///   再绕标定角度 camCalibAgl 旋转，角度加 offsetA 并归一 ±180。
/// 可选 offsetX/offsetY 平移补偿（dscam 中在跟踪侧使用，此处直接叠加）。
VisionWorldPoint pixelToWorld({
  required double row,
  required double col,
  required double angleDeg,
  required int imageWid,
  required int imageHei,
  double camPixelMm = 0.1,
  double camCalibAgl = 0,
  double offsetX = 0,
  double offsetY = 0,
  double offsetA = 0,
}) {
  final x1 = -1 * (0.5 * imageWid - col) * camPixelMm;
  final y1 = (0.5 * imageHei - row) * camPixelMm;
  final r = coordinateRotation(x1, y1, camCalibAgl);
  var wa = angleDeg + offsetA;
  if (wa > 180) wa -= 360;
  if (wa < -180) wa += 360;
  return VisionWorldPoint(r.x + offsetX, r.y + offsetY, wa);
}

/// 「跟随」刚体变换（对齐 dscam FindLine::transformPoint /
/// FindCircle::transformMeasure）：把 ROI (row, col, phi°) 按
/// 跟随行的匹配位姿 (poseRow, poseCol, poseAgl°) 变换。
///
/// 旋转矩阵 R=[[ca,-sa],[sa,ca]] 作用在 (row, col) 上，角度直接叠加：
///   baseRow = poseRow + ca*origRow - sa*origCol
///   baseCol = poseCol + sa*origRow + ca*origCol
///   baseAgl += poseAgl
({double row, double col, double phiDeg}) transformRoiPoint({
  required double row,
  required double col,
  required double phiDeg,
  required double poseRow,
  required double poseCol,
  required double poseAglDeg,
}) {
  final rad = poseAglDeg * math.pi / 180.0;
  final ca = math.cos(rad);
  final sa = math.sin(rad);
  return (
    row: poseRow + ca * row - sa * col,
    col: poseCol + sa * row + ca * col,
    phiDeg: phiDeg + poseAglDeg,
  );
}

/// OUT_DELTA 的 global_rcan → 世界坐标表（对齐 dscam rcan_to_world 的
/// 坐标换算部分；皮带方向排序属于发送链路，暂不实现）。
/// 输入每行 [row, col, agl(°), n]，输出每行 [x, y, a(°), n]（x/y 为 mm）。
List<List<double>> rcanToWorld(
  List<List<double>> rcan, {
  required int imageWid,
  required int imageHei,
  double camPixelMm = 0.1,
  double camCalibAgl = 0,
  double offsetA = 0,
}) {
  final out = <List<double>>[];
  for (final r in rcan) {
    if (r.length < 4) continue;
    final w = pixelToWorld(
      row: r[0],
      col: r[1],
      angleDeg: r[2],
      imageWid: imageWid,
      imageHei: imageHei,
      camPixelMm: camPixelMm,
      camCalibAgl: camCalibAgl,
      offsetA: offsetA,
    );
    out.add([w.x, w.y, w.a, r[3]]);
  }
  return out;
}

/// OUT_DELTA 的 offset 补偿（对齐 dscam：offsetx/y 加在像素 row/col 上，
/// 且随产品角度 pa 旋转补偿）：
///   add_x = offsetx*cos(pa) - offsety*sin(pa)
///   add_y = offsetx*sin(pa) + offsety*cos(pa)
///   pr += add_x; pc += add_y; pa += offseta
({double row, double col, double agl}) applyOutDeltaOffset({
  required double row,
  required double col,
  required double agl,
  required double offsetx,
  required double offsety,
  required double offseta,
}) {
  final rad = agl * math.pi / 180.0;
  final ca = math.cos(rad);
  final sa = math.sin(rad);
  final addX = offsetx * ca - offsety * sa;
  final addY = offsetx * sa + offsety * ca;
  return (row: row + addX, col: col + addY, agl: agl + offseta);
}

/// 最小二乘拟合直线（卡尺边缘点集，纯 Dart）。
/// 返回 (vx, vy, x0, y0)：方向向量 + 线上一点（对齐 OpenCV fitLine 输出）。
({double vx, double vy, double x0, double y0}) fitLineFromPoints(
    List<Offset> pts) {
  if (pts.length < 2) {
    throw ArgumentError('fitLineFromPoints: 需要至少 2 个点');
  }
  var sx = 0.0, sy = 0.0;
  for (final p in pts) {
    sx += p.dx;
    sy += p.dy;
  }
  final cx = sx / pts.length;
  final cy = sy / pts.length;
  var sxx = 0.0, syy = 0.0, sxy = 0.0;
  for (final p in pts) {
    final dx = p.dx - cx;
    final dy = p.dy - cy;
    sxx += dx * dx;
    syy += dy * dy;
    sxy += dx * dy;
  }
  // 主方向 = 最大特征值对应的特征向量
  final theta = 0.5 * math.atan2(2 * sxy, sxx - syy);
  return (vx: math.cos(theta), vy: math.sin(theta), x0: cx, y0: cy);
}

/// 代数圆拟合（Kasa 法，纯 Dart）。
/// 解 x²+y² + D·x + E·y + F = 0 的最小二乘。
({double cx, double cy, double r}) fitCircleFromPoints(List<Offset> pts) {
  if (pts.length < 3) {
    throw ArgumentError('fitCircleFromPoints: 需要至少 3 个点');
  }
  double sxx = 0, sxy = 0, syy = 0, sx = 0, sy = 0;
  double sxz = 0, syz = 0, sz = 0;
  final n = pts.length;
  for (final p in pts) {
    final z = p.dx * p.dx + p.dy * p.dy;
    sxx += p.dx * p.dx;
    sxy += p.dx * p.dy;
    syy += p.dy * p.dy;
    sx += p.dx;
    sy += p.dy;
    sxz += p.dx * z;
    syz += p.dy * z;
    sz += z;
  }
  // [sxx sxy sx; sxy syy sy; sx sy n] * [D E F]' = -[sxz syz sz]'
  final det = sxx * (syy * n - sy * sy) -
      sxy * (sxy * n - sy * sx) +
      sx * (sxy * sy - syy * sx);
  if (det.abs() < 1e-9) {
    throw ArgumentError('fitCircleFromPoints: 点集退化，无法拟合圆');
  }
  final b0 = -sxz, b1 = -syz, b2 = -sz;
  final d = (b0 * (syy * n - sy * sy) -
          sxy * (b1 * n - sy * b2) +
          sx * (b1 * sy - syy * b2)) /
      det;
  final e = (sxx * (b1 * n - sy * b2) -
          b0 * (sxy * n - sy * sx) +
          sx * (sxy * b2 - b1 * sx)) /
      det;
  final f = (sxx * (syy * b2 - b1 * sy) -
          sxy * (sxy * b2 - b1 * sx) +
          b0 * (sxy * sy - syy * sx)) /
      det;
  final cx = -d / 2;
  final cy = -e / 2;
  final r2 = cx * cx + cy * cy - f;
  if (r2 <= 0) {
    throw ArgumentError('fitCircleFromPoints: 拟合半径非正值');
  }
  return (cx: cx, cy: cy, r: math.sqrt(r2));
}
