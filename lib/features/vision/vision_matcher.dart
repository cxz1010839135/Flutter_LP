import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:opencv_dart/opencv_dart.dart' as cv;

import 'vision_calib.dart';
import 'vision_roi.dart';
import 'vision_step_model.dart';

/// OpenCV FFI 图像处理（模仿 dscam shapemodel / findline / findcircle）。
///
/// 输入一律为 8 位单通道灰度 [cv.Mat]；ROI 用图像像素坐标（y=row、x=col）。
/// 输出结果字段与顺序对齐 dscam out_res：
/// - 模板匹配 [row, col, angle(°), score]
/// - 找直线 [rowBegin, colBegin, rowEnd, colEnd]
/// - 找圆 [row, col, radius]
class VisionMatcher {
  /// 把图像像素 ROI 转为 OpenCV Rect 并夹取到图像范围内。
  static cv.Rect toCvRect(Rect r, int imgW, int imgH, {double inflate = 0}) {
    final rr = r.inflate(inflate);
    final left = rr.left.floor().clamp(0, imgW - 1);
    final top = rr.top.floor().clamp(0, imgH - 1);
    final right = rr.right.ceil().clamp(left + 1, imgW);
    final bottom = rr.bottom.ceil().clamp(top + 1, imgH);
    return cv.Rect(left, top, right - left, bottom - top);
  }

  /// 解码任意图片字节 → BGR Mat（供页面加载本地图片用）。
  static cv.Mat decodeBgr(Uint8List bytes) =>
      cv.imdecode(bytes, cv.IMREAD_COLOR);

  /// BGR → 8 位单通道灰度。
  static cv.Mat bgrToGray(cv.Mat bgr) {
    final gray = cv.cvtColor(bgr, cv.COLOR_BGR2GRAY);
    return gray;
  }

  /// 旋转模板匹配（模仿 dscam shapemodel：角度范围搜索 + 多目标输出）。
  ///
  /// 角度语义对齐 HALCON find_shape_model：从 [angleStart] 起扫
  /// [angleExtent] 度（默认 -180/360 = 全角度）。简化实现：把整幅图按
  /// 角度旋转后与正立模板做 NCC（TM_CCOEFF_NORMED），对全部角度的结果做
  /// 全局极值搜索 + 邻域抑制；目标角度 = 旋转角的相反数。
  static List<MatchResult> matchTemplateRotated({
    required cv.Mat gray,
    required Rect templRoi,
    double angleStart = -180,
    double angleExtent = 360,
    double scoreThreshold = 0.6,
    int maxMatches = 1,
  }) {
    final imgW = gray.cols;
    final imgH = gray.rows;
    final rect = toCvRect(templRoi, imgW, imgH);
    if (rect.width < 8 || rect.height < 8) {
      throw ArgumentError('模板框太小（宽高至少 8px）');
    }
    final templ = gray.region(rect);
    final tw = templ.cols.toDouble();
    final th = templ.rows.toDouble();
    final cx = imgW / 2.0;
    final cy = imgH / 2.0;

    // 各角度的匹配结果（角度 → 结果矩阵）
    final results = <({double angle, cv.Mat mat})>[];
    void addResult(double a) {
      if (a == 0) {
        results.add(
            (angle: 0.0, mat: cv.matchTemplate(gray, templ, cv.TM_CCOEFF_NORMED)));
        return;
      }
      final m = cv.getRotationMatrix2D(cv.Point2f(cx, cy), a, 1.0);
      final rotated = cv.warpAffine(gray, m, (imgW, imgH));
      final res = cv.matchTemplate(rotated, templ, cv.TM_CCOEFF_NORMED);
      rotated.dispose();
      results.add((angle: a, mat: res));
    }

    if (angleExtent <= 0) {
      addResult(0);
    } else {
      // 全角度扫描太慢时加大步进（简化实现的性能保护）
      final step = angleExtent > 120 ? 2.0 : 1.0;
      final n = math.max(1, (angleExtent / step).round());
      for (var i = 0; i <= n; i++) {
        addResult(angleStart + i * step);
      }
    }

    final matches = <MatchResult>[];
    try {
      final rw = results.first.mat.cols;
      final rh = results.first.mat.rows;
      for (var k = 0; k < maxMatches; k++) {
        // 全局最优
        var bestScore = -2.0;
        var bestIdx = -1;
        cv.Point? bestLoc;
        for (var i = 0; i < results.length; i++) {
          final (_, maxV, _, maxLoc) = cv.minMaxLoc(results[i].mat);
          if (maxV > bestScore) {
            bestScore = maxV;
            bestIdx = i;
            bestLoc = maxLoc;
          }
        }
        if (bestIdx < 0 || bestLoc == null || bestScore < scoreThreshold) break;

        final a = results[bestIdx].angle;
        // 旋转帧内的匹配中心 → 映射回原图
        final qx = bestLoc.x + tw / 2;
        final qy = bestLoc.y + th / 2;
        final back = _rotateAbout(cx, cy, qx, qy, -a);
        matches.add(MatchResult(back.y, back.x, -a, bestScore));

        // 邻域抑制：把同一物理位置在各角度结果中的对应区域压到阈值之下
        for (final r in results) {
          final q = _rotateAbout(cx, cy, back.x, back.y, r.angle);
          final sx = (q.x - tw / 2 - tw / 2).floor();
          final sy = (q.y - th / 2 - th / 2).floor();
          _suppress(
            r.mat,
            math.max(0, sx),
            math.max(0, sy),
            math.min(rw - 1, sx + tw.ceil()),
            math.min(rh - 1, sy + th.ceil()),
          );
        }
      }
    } finally {
      templ.dispose();
      for (final r in results) {
        r.mat.dispose();
      }
    }
    // 按得分降序
    matches.sort((x, y) => y.score.compareTo(x.score));
    return matches;
  }

  static ({double x, double y}) _rotateAbout(
      double cx, double cy, double px, double py, double deg) {
    final rad = deg * math.pi / 180.0;
    final c = math.cos(rad);
    final s = math.sin(rad);
    final dx = px - cx;
    final dy = py - cy;
    return (x: cx + dx * c - dy * s, y: cy + dx * s + dy * c);
  }

  /// 把结果矩阵 [x0,y0]×[x1,y1] 区域填成 -2（远低于任何 NCC 得分）。
  static void _suppress(cv.Mat res, int x0, int y0, int x1, int y1) {
    final data = res.data;
    final bd = ByteData.view(data.buffer, data.offsetInBytes, data.length);
    final w = res.cols;
    for (var y = y0; y <= y1; y++) {
      for (var x = x0; x <= x1; x++) {
        bd.setFloat32((y * w + x) * 4, -2.0, Endian.little);
      }
    }
  }

  /// 卡尺找直线（模仿 dscam findline）：rect2 卡尺区域内采集 Canny 边缘点
  /// → 最小二乘拟合直线 → 投影取端点。
  ///
  /// 输出对齐 dscam [rowBegin, colBegin, rowEnd, colEnd]。
  /// in_para 中的 cut/width/transition/select/maxdis 由上位机原样下发，
  /// 简化实现暂不参与内部算法；threshold 映射为 Canny 阈值。
  static LineResult? findLineInRoi(
    cv.Mat gray,
    VisionRoiShape roi, {
    double threshold = 30,
  }) {
    if (roi.type != VisionRoiType.rect2) {
      throw ArgumentError('找直线需要 rect2 卡尺区域');
    }
    final imgW = gray.cols;
    final imgH = gray.rows;
    final half = math.max(1.0, threshold * 3);
    final search = toCvRect(roi.rect2Bounds, imgW, imgH, inflate: 4);
    final crop = gray.region(search);
    final pts = <Offset>[];
    try {
      final edges = cv.canny(crop, threshold, half);
      final nz = cv.findNonZero(edges);
      try {
        pts.addAll(_nonZeroPoints(nz, search.x, search.y));
      } finally {
        nz.dispose();
        edges.dispose();
      }
    } finally {
      crop.dispose();
    }
    // 只保留卡尺矩形内的点（主轴 ±len1、次轴 ±len2）
    final inBand = <Offset>[];
    for (final p in pts) {
      final d = p - roi.p1;
      final u = d.dx * roi.axisDir.dx + d.dy * roi.axisDir.dy;
      final v = d.dx * roi.axisPerp.dx + d.dy * roi.axisPerp.dy;
      if (u.abs() <= roi.len1 && v.abs() <= roi.len2) inBand.add(p);
    }
    if (inBand.length < 2) return null;

    final fit = fitLineFromPoints(inBand);
    // 把边缘点投影到主方向，取投影范围作为线段端点
    var tMin = double.infinity;
    var tMax = -double.infinity;
    for (final p in inBand) {
      final t = (p.dx - fit.x0) * fit.vx + (p.dy - fit.y0) * fit.vy;
      if (t < tMin) tMin = t;
      if (t > tMax) tMax = t;
    }
    final ex0 = fit.x0 + fit.vx * tMin;
    final ey0 = fit.y0 + fit.vy * tMin;
    final ex1 = fit.x0 + fit.vx * tMax;
    final ey1 = fit.y0 + fit.vy * tMax;
    return LineResult(ey0, ex0, ey1, ex1, inBand.length);
  }

  /// 圆环卡尺找圆（模仿 dscam findcircle）：圆 ROI 半径 ±len1 像素内
  /// 采集 Canny 边缘点 → 代数最小二乘拟合圆。
  ///
  /// 输出对齐 dscam [row, col, radius]。
  /// in_para 中的 cut/len2/transition/select/maxdis/serchdir 由上位机原样
  /// 下发，简化实现暂不参与内部算法；extentagl>0 时只在对应弧段取点。
  static CircleResult? findCircleInRoi(
    cv.Mat gray,
    VisionRoiShape roi, {
    double len1 = 20,
    double threshold = 15,
    double startagl = 0,
    double extentagl = 0,
  }) {
    if (roi.type != VisionRoiType.circle) {
      throw ArgumentError('找圆需要 circle 圆形区域');
    }
    final imgW = gray.cols;
    final imgH = gray.rows;
    final c = roi.p1;
    final r = roi.len1;
    final search = toCvRect(
      Rect.fromCircle(center: c, radius: math.max(1.0, r)),
      imgW,
      imgH,
      inflate: len1 + 4,
    );
    final crop = gray.region(search);
    final pts = <Offset>[];
    try {
      final half = math.max(1.0, threshold * 3);
      final edges = cv.canny(crop, threshold, half);
      final nz = cv.findNonZero(edges);
      try {
        pts.addAll(_nonZeroPoints(nz, search.x, search.y));
      } finally {
        nz.dispose();
        edges.dispose();
      }
    } finally {
      crop.dispose();
    }
    final ext = extentagl.clamp(0.0, 360.0).toDouble();
    final inBand = <Offset>[];
    for (final p in pts) {
      final d = (p - c).distance;
      if ((d - r).abs() > len1) continue;
      if (ext > 0 && !_inArc(p, c, startagl, ext)) continue;
      inBand.add(p);
    }
    if (inBand.length < 3) return null;
    final fit = fitCircleFromPoints(inBand);
    return CircleResult(fit.cy, fit.cx, fit.r, inBand.length);
  }

  /// 点是否落在弧段 [startagl, startagl+extentagl] 内（phi 语义 ±180）。
  static bool _inArc(Offset p, Offset c, double startagl, double extentagl) {
    final a =
        math.atan2(-(p.dy - c.dy), p.dx - c.dx) * 180.0 / math.pi;
    var s = ((startagl + 180.0) % 360.0) - 180.0;
    var rel = a - s;
    rel = ((rel + 180.0) % 360.0) - 180.0;
    return rel >= 0 && rel <= extentagl;
  }

  /// findNonZero 结果（Nx1 CV_32SC2）→ 图像坐标点集。
  static List<Offset> _nonZeroPoints(cv.Mat nz, int offX, int offY) {
    final total = nz.rows * nz.cols;
    final out = <Offset>[];
    if (total <= 0) return out;
    final data = nz.data;
    final i32 = Int32List.view(
      data.buffer,
      data.offsetInBytes,
      math.min(total * 2, data.length ~/ 4),
    );
    for (var i = 0; i + 1 < i32.length; i += 2) {
      out.add(Offset((i32[i] + offX).toDouble(), (i32[i + 1] + offY).toDouble()));
    }
    return out;
  }
}
