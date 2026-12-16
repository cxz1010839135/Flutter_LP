import 'dart:math' as math;

/// dscam 公式计算（CAL_ARITH / OUT_DELTA 共用）的 Dart 移植。
///
/// 逐条对齐 `D:\Adroid_ws\dscam_v1.5\dscam\vision\arith.cpp` 的
/// `arith::cmdToVal` 与 `cal.cpp` 的 18 个几何函数：
/// - 词组：`V行` / `V行.位`（引用步骤 outdata）、数字、`fun(...)`、`(表达式)`
/// - 运算符：`+ - * /`（逐行逐元素）与 `;`（逐行拼接）
/// - 词组数必须为奇数，偶数位=数值词组、奇数位=运算符
/// - 返回值 = 每产品一行 `List<double>`（对齐 dscam `out_res` 的
///   `vector<vector<double>>`）；解析/计算失败返回 null（对应 cmdToVal 返回 false）
///
/// 注意：dscam 的函数输入输出坐标语义是 (x, y) = (col, row) 直角坐标，
/// 与图像 (row, col) 无关；角度单位一律为度。

/// 计算 [instr] 公式。[cube] 为各步骤 outdata（index=步骤序号），
/// 每个元素是「每产品一行」的数值表。
List<List<double>>? cmdToVal(String instr, List<List<List<double>>> cube) {
  final tokens = _tokenize(instr);
  if (tokens == null || tokens.isEmpty) return null;
  final n = tokens.length;
  if (n.isEven) return null; // 词组数必须为奇数
  for (var i = 0; i < n; i++) {
    final numeric = i.isEven;
    final mod = tokens[i].$1;
    final ok = numeric
        ? (mod == 1 || mod == 2 || mod == 3 || mod == 5)
        : (mod == 4 || mod == 6);
    if (!ok) return null;
  }

  // 逐词组求值（每个词组结果 = 每产品一行）；仅偶数位为数值词组
  final groups = <List<List<double>>>[];
  for (var g = 0; g < n; g += 2) {
    final v = _evalGroup(tokens[g], cube);
    if (v == null) return null;
    groups.add(v);
  }
  if (n == 1) return groups[0];

  // 所有词组的产品行数必须一致
  final rows = groups[0].length;
  for (final g in groups) {
    if (g.length != rows) return null;
  }

  var cur = groups[0];
  for (var i = 1; i < n; i += 2) {
    final (mod, text) = tokens[i];
    // 第 i 个运算符连接第 i~/2 与 i~/2+1 个词组（cur 已累积左侧结果）
    final rhs = groups[(i + 1) ~/ 2];
    switch (mod) {
      case 4: // + - * / 逐行逐元素
        final out = <List<double>>[];
        final op = text[0];
        for (var m = 0; m < rows; m++) {
          final a = cur[m];
          final b = rhs[m];
          // 对齐 dscam：空行或长度不一致 → 该行置空继续
          if (a.isEmpty || a.length != b.length) {
            out.add(const <double>[]);
            continue;
          }
          final row = <double>[];
          for (var k = 0; k < a.length; k++) {
            switch (op) {
              case '+':
                row.add(a[k] + b[k]);
              case '-':
                row.add(a[k] - b[k]);
              case '*':
                row.add(a[k] * b[k]);
              case '/':
                if (b[k] == 0) return null;
                row.add(a[k] / b[k]);
              default:
                return null;
            }
          }
          out.add(row);
        }
        cur = out;
      case 6: // ; 逐行拼接（任一行空 → 结果行空）
        final out = <List<double>>[];
        for (var m = 0; m < rows; m++) {
          final a = cur[m];
          final b = rhs[m];
          if (a.isEmpty || b.isEmpty) {
            out.add(const <double>[]);
            continue;
          }
          out.add([...a, ...b]);
        }
        cur = out;
      default:
        return null;
    }
  }
  return cur;
}

/// 词组 = (分类, 原文)。
/// 1=V引用 2=数字 3=函数 4=运算符+-*/ 5=括号 6=分号。
typedef _Token = (int, String);

/// 分词（对齐 dscam arith.cpp 的字符分类规则）。
List<_Token>? _tokenize(String s) {
  final tokens = <_Token>[];
  var i = 0;
  while (i < s.length) {
    final c = s[i];
    if (c == ' ' || c == '\t' || c == '\r' || c == '\n') {
      i++;
      continue;
    }
    if (c == 'V') {
      // V行 或 V行.位（对齐 dscam：仅大写 V 是引用词组；小写 v 属于函数名）
      final start = i;
      i++;
      while (i < s.length && (_isDigit(s[i]) || s[i] == '.')) {
        i++;
      }
      if (i == start + 1) return null; // V 后必须跟数字
      tokens.add((1, s.substring(start, i)));
      continue;
    }
    if (_isDigit(c) || c == '.') {
      final start = i;
      i++;
      while (i < s.length && (_isDigit(s[i]) || s[i] == '.')) {
        i++;
      }
      tokens.add((2, s.substring(start, i)));
      continue;
    }
    if (c == '-') {
      // 前一个词组不是数值词组（或开头）且后面是数字 → 负号并入数字
      final prevIsNumeric = tokens.isNotEmpty &&
          (tokens.last.$1 == 1 ||
              tokens.last.$1 == 2 ||
              tokens.last.$1 == 3 ||
              tokens.last.$1 == 5);
      final nextIsNum = i + 1 < s.length && (_isDigit(s[i + 1]) || s[i + 1] == '.');
      if (!prevIsNumeric && nextIsNum) {
        final start = i;
        i++;
        while (i < s.length && (_isDigit(s[i]) || s[i] == '.')) {
          i++;
        }
        tokens.add((2, s.substring(start, i)));
        continue;
      }
      tokens.add((4, '-'));
      i++;
      continue;
    }
    if (c == '+' || c == '*' || c == '/') {
      tokens.add((4, c));
      i++;
      continue;
    }
    if (c == ';') {
      tokens.add((6, ';'));
      i++;
      continue;
    }
    if (c == '(') {
      // 括号词组：( 表达式 )，嵌套计数到配对的 ')'
      var seg = 0;
      final start = i;
      while (i < s.length) {
        if (s[i] == '(') seg++;
        if (s[i] == ')') seg--;
        i++;
        if (seg == 0) break;
      }
      if (seg != 0) return null;
      tokens.add((5, s.substring(start, i)));
      continue;
    }
    if (c == ')') return null; // 无配对左括号
    if (_isLower(c)) {
      // 函数词组：函数名( ... )，嵌套计数
      if (i + 3 >= s.length) return null;
      final name = s.substring(i, i + 3);
      if (!_calFuncs.containsKey(name)) return null;
      final nameStart = i;
      i += 3;
      if (i >= s.length || s[i] != '(') return null;
      var seg = 1;
      i++;
      while (i < s.length && seg > 0) {
        if (s[i] == '(') seg++;
        if (s[i] == ')') seg--;
        i++;
      }
      if (seg != 0) return null;
      tokens.add((3, s.substring(nameStart, i))); // name(...)
      continue;
    }
    return null; // 未知字符
  }
  return tokens;
}

bool _isDigit(String c) =>
    (c.codeUnitAt(0) >= 0x30 && c.codeUnitAt(0) <= 0x39);
bool _isLower(String c) =>
    (c.codeUnitAt(0) >= 0x61 && c.codeUnitAt(0) <= 0x7A);

/// 求单个数值词组，返回每产品一行。
List<List<double>>? _evalGroup(_Token token, List<List<List<double>>> cube) {
  final (mod, text) = token;
  switch (mod) {
    case 1: // V行 或 V行.位
      final parts = text.substring(1).split('.');
      final rowIdx = int.tryParse(parts[0]);
      if (rowIdx == null) return null;
      if (rowIdx < 0 || rowIdx >= cube.length) return null;
      final data = cube[rowIdx];
      if (parts.length == 1) {
        return [for (final r in data) List<double>.of(r)];
      }
      final bit = int.tryParse(parts[1]);
      if (bit == null) return null;
      final out = <List<double>>[];
      for (final r in data) {
        if (bit < 0 || bit >= r.length) return null;
        out.add([r[bit]]);
      }
      return out;
    case 2: // 数字
      final v = double.tryParse(text);
      if (v == null) return null;
      return [
        [v]
      ];
    case 3: // 函数
      final name = text.substring(0, 3);
      final inner = text.substring(4, text.length - 1); // 去掉 name( 与 )
      final args = cmdToVal(inner, cube);
      if (args == null) return null;
      final fn = _calFuncs[name]!;
      final out = <List<double>>[];
      for (final row in args) {
        final r = fn(row);
        // 对齐 dscam：单行失败置空行，不整体失败
        out.add(r ?? const <double>[]);
      }
      return out;
    case 5: // 括号：内容为完整公式，递归求值
      return cmdToVal(text.substring(1, text.length - 1), cube);
    default:
      return null;
  }
}

// ---------------------------------------------------------------------------
// cal.cpp 18 个几何函数（输入输出坐标语义 (x, y)，角度单位度）
// ---------------------------------------------------------------------------

typedef CalFn = List<double>? Function(List<double> v);

/// 直线 AB 与 X 轴正方向夹角 [0,180]。
List<double>? _lgx(List<double> v) {
  if (v.length != 4) return null;
  final x1 = v[2] - v[0], y1 = v[3] - v[1];
  final mag1 = math.sqrt(x1 * x1 + y1 * y1);
  if (mag1 == 0.0) return null;
  final cosVal = (x1 / mag1).clamp(-1.0, 1.0);
  return [math.acos(cosVal) * 180.0 / math.pi];
}

/// 直线 AB 与 Y 轴正方向夹角 [0,180]。
List<double>? _lgy(List<double> v) {
  if (v.length != 4) return null;
  final x1 = v[2] - v[0], y1 = v[3] - v[1];
  final mag1 = math.sqrt(x1 * x1 + y1 * y1);
  if (mag1 == 0.0) return null;
  final cosVal = (y1 / mag1).clamp(-1.0, 1.0);
  return [math.acos(cosVal) * 180.0 / math.pi];
}

/// 直线 AB 与 X 轴正方向夹角 [0,360)。
List<double>? _lgw(List<double> v) {
  final vx = _lgx(v), vy = _lgy(v);
  if (vx == null || vy == null) return null;
  return [vy[0] > 90 ? 360 - vx[0] : vx[0]];
}

/// 逐元素绝对值。
List<double>? _abs(List<double> v) {
  if (v.isEmpty) return null;
  return [for (final x in v) x.abs()];
}

/// 最大值。
List<double>? _max(List<double> v) {
  if (v.isEmpty) return null;
  var m = v[0];
  for (var i = 1; i < v.length; i++) {
    if (m < v[i]) m = v[i];
  }
  return [m];
}

/// 最小值。
List<double>? _min(List<double> v) {
  if (v.isEmpty) return null;
  var m = v[0];
  for (var i = 1; i < v.length; i++) {
    if (m > v[i]) m = v[i];
  }
  return [m];
}

/// 两直线 AB、CD 间距离：先求角平分线，再 dis 四距离 |d1+d2-d3-d4|/2。
List<double>? _lst(List<double> v) {
  if (v.length != 8) return null;
  final md = _mdl(v);
  if (md == null) return null;
  final eX = md[0], eY = md[1], fX = md[2], fY = md[3];
  double? disTo(double px, double py) =>
      _dis([px, py, eX, eY, fX, fY])?[0];
  final d1 = disTo(v[0], v[1]);
  final d2 = disTo(v[2], v[3]);
  final d3 = disTo(v[4], v[5]);
  final d4 = disTo(v[6], v[7]);
  if (d1 == null || d2 == null || d3 == null || d4 == null) return null;
  return [(d1 + d2 - d3 - d4).abs() / 2];
}

/// 点 A 到直线 BC 的（带符号）距离：dir<0 时为负。
List<double>? _dis(List<double> v) {
  if (v.length != 6) return null;
  final ax = v[0], ay = v[1], bx = v[2], by = v[3], cx = v[4], cy = v[5];
  final bc = math.sqrt((cy - by) * (cy - by) + (cx - bx) * (cx - bx));
  final ab = math.sqrt((by - ay) * (by - ay) + (bx - ax) * (bx - ax));
  if (bc == 0) return null;
  if (ab == 0) return [0];
  var cos = ((bx - ax) * (bx - cx) + (by - ay) * (by - cy)) / (bc * ab);
  cos = cos.clamp(-1.0, 1.0);
  var cd = ab * math.sqrt(1 - cos * cos);
  final dir = (ax - cx) * (by - cy) - (ay - cy) * (bx - cx);
  if (dir < 0) cd = -cd;
  return [cd];
}

/// 两点 AB 距离。
List<double>? _dst(List<double> v) {
  if (v.length != 4) return null;
  return [math.sqrt((v[0] - v[2]) * (v[0] - v[2]) + (v[1] - v[3]) * (v[1] - v[3]))];
}

/// 两直线 AB、CD 夹角 [0,180]。
List<double>? _agl(List<double> v) {
  if (v.length != 8) return null;
  final x1 = v[2] - v[0], y1 = v[3] - v[1];
  final x2 = v[6] - v[4], y2 = v[7] - v[5];
  if (x1 == 0 && x2 == 0 && y1 == 0 && y2 == 0) return null;
  final m1 = math.sqrt(x1 * x1 + y1 * y1);
  final m2 = math.sqrt(x2 * x2 + y2 * y2);
  if (m1 == 0 || m2 == 0) return null;
  final a = math.acos(((x1 * x2 + y1 * y2) / (m1 * m2)).clamp(-1.0, 1.0));
  return [a * 180 / math.pi];
}

/// 两直线 AB、CD 交点 (x, y)。
List<double>? _csp(List<double> v) {
  if (v.length != 8) return null;
  final ax = v[0], ay = v[1], bx = v[2], by = v[3];
  final cx = v[4], cy = v[5], dx = v[6], dy = v[7];
  if (ax == bx && ay == by) return null;
  if (cx == dx && cy == dy) return null;
  if (ax == bx) {
    if (cx == dx) return null;
    final k2 = (cy - dy) / (cx - dx);
    final xo = ax;
    final yo = k2 * (xo - cx) + cy;
    return [xo, yo];
  }
  if (cx == dx) {
    final k1 = (ay - by) / (ax - bx);
    final xo = cx;
    final yo = k1 * (xo - ax) + ay;
    return [xo, yo];
  }
  final k1 = (ay - by) / (ax - bx);
  final k2 = (cy - dy) / (cx - dx);
  if (k1 == k2) return null;
  final xo = (k1 * ax - k2 * cx - ay + cy) / (k1 - k2);
  final yo = k1 * (xo - ax) + ay;
  return [xo, yo];
}

/// 点 A 到直线 BC 的垂足 (x, y)。
List<double>? _vtl(List<double> v) {
  if (v.length != 6) return null;
  final ax = v[0], ay = v[1], bx = v[2], by = v[3], cx = v[4], cy = v[5];
  double mx, my;
  if (bx == cx && by == cy) return null;
  if (ax == cx && ay == cy || ax == bx && ay == by) {
    mx = ax;
    my = ay;
  } else {
    final x1 = bx - ax, x2 = ax - cx, y1 = by - ay, y2 = ay - cy;
    if ((x1 * x2 + y1 * y2) * (x1 * x2 + y1 * y2) ==
        (x1 * x1 + y1 * y1) * (x2 * x2 + y2 * y2)) {
      mx = ax;
      my = ay;
    } else {
      final k = ((ax - bx) * (cx - bx) + (ay - by) * (cy - by)) /
          ((cx - bx) * (cx - bx) + (cy - by) * (cy - by));
      mx = bx + k * (cx - bx);
      my = by + k * (cy - by);
    }
  }
  return [mx, my];
}

/// 最小二乘拟合直线（输入偶数个 (x,y) 点），输出两点 (x1,y1,x2,y2)。
/// 两点且不同 → 原样返回；X 跨度过小 → 垂直线 (avgX,0)-(avgX,1)。
List<double>? _ftl(List<double> v) {
  final n = v.length;
  if (n < 4 || n.isOdd) return null;
  if (n == 4 && (v[0] != v[2] || v[1] != v[3])) {
    return [v[0], v[1], v[2], v[3]];
  }
  final pointCount = n ~/ 2;
  var sumX = 0.0, sumY = 0.0, sumXx = 0.0, sumXy = 0.0;
  var minX = v[0], maxX = v[0];
  for (var i = 0; i < n; i += 2) {
    final x = v[i], y = v[i + 1];
    sumX += x;
    sumY += y;
    sumXx += x * x;
    sumXy += x * y;
    if (x < minX) minX = x;
    if (x > maxX) maxX = x;
  }
  final avgX = sumX / pointCount, avgY = sumY / pointCount;
  if ((maxX - minX) < 1e-9) {
    return [avgX, 0.0, avgX, 1.0];
  }
  final denominator = pointCount * sumXx - sumX * sumX;
  if (denominator.abs() < 1e-9) return null;
  final k = (pointCount * sumXy - sumX * sumY) / denominator;
  final b = avgY - k * avgX;
  return [minX, k * minX + b, maxX, k * maxX + b];
}

/// 两点 AB 中点。
List<double>? _mdp(List<double> v) {
  if (v.length != 4) return null;
  return [(v[0] + v[2]) / 2, (v[1] + v[3]) / 2];
}

/// 两直线 AB、CD 的角平分线两点（对齐 dscam cal::mdl 的完整分支）。
List<double>? _mdl(List<double> v) {
  if (v.length != 8) return null;
  var ax = v[0], ay = v[1], bx = v[2], by = v[3];
  var cx = v[4], cy = v[5], dx = v[6], dy = v[7];
  if (ax > bx) {
    final t0 = ax, t1 = ay;
    ax = bx;
    ay = by;
    bx = t0;
    by = t1;
  }
  if (cx > dx) {
    final t0 = cx, t1 = cy;
    cx = dx;
    cy = dy;
    dx = t0;
    dy = t1;
  }
  final abcd = _agl([ax, ay, bx, by, cx, cy, dx, dy]);
  if (abcd == null) return null;
  var aglAbcd = abcd[0]; // [0,180]
  if (aglAbcd == 180) aglAbcd -= 180;

  double signedAgl(List<double> seg) {
    final g = _lgx(seg)!; // [0,180]
    var a = g[0];
    if (a >= 90) a = 180 - a; // [0,90]
    if ((seg[2] - seg[0]) != 0) {
      if (((seg[3] - seg[1]) / (seg[2] - seg[0])) < 0) a = -a;
    }
    if (a == 90) a = -90; // [-90,90)
    return a;
  }

  var aglCd = signedAgl([cx, cy, dx, dy]);
  var aglAb = signedAgl([ax, ay, bx, by]);
  var agl = (aglCd + aglAb) / 2;
  if (aglAbcd > 90) {
    // 夹角为钝角时取锐角，并交换 AB 两端
    agl += 90;
    if (agl >= 180) agl -= 180;
    final t0 = ax, t1 = ay;
    ax = bx;
    ay = by;
    bx = t0;
    by = t1;
  }

  double m1x, m1y, m2x, m2y;
  if (agl == -90 || agl == 90) {
    // 中分线与 Y 轴平行
    m1x = (ax + cx) / 2;
    m1y = (ay + cy) / 2;
    m2x = (bx + dx) / 2;
    m2y = (by + dy) / 2;
    if (m1y == m2y) m2y += 1;
  } else {
    final e = _csp([ax, ay, bx, by, cx, cy, dx, dy]);
    if (e == null) {
      // 两直线平行：取两端点中点连线
      m1x = (ax + cx) / 2;
      m1y = (ay + cy) / 2;
      m2x = (bx + dx) / 2;
      m2y = (by + dy) / 2;
    } else {
      final ex = e[0], ey = e[1];
      final fx = ex + 10;
      final fy = math.tan(agl * math.pi / 180) * (fx - ex) + ey;
      final xs = <double>[], ys = <double>[];
      for (final pair in [
        [ax, ay, cx, cy],
        [bx, by, dx, dy],
        [bx, by, cx, cy],
        [ax, ay, dx, dy],
      ]) {
        final p = _csp([ex, ey, fx, fy, pair[0], pair[1], pair[2], pair[3]]);
        if (p != null) {
          xs.add(p[0]);
          ys.add(p[1]);
        }
      }
      if (xs.length < 2) return null;
      m1x = xs[0];
      m1y = ys[0];
      m2x = xs[0];
      m2y = ys[0];
      for (var i = 0; i < xs.length; i++) {
        if (m1x > xs[i]) {
          m1x = xs[i];
          m1y = ys[i];
        }
        if (m2x < xs[i]) {
          m2x = xs[i];
          m2y = ys[i];
        }
      }
      if (m1x == m2x) {
        for (var i = 0; i < xs.length; i++) {
          if (m1y > ys[i]) {
            m1x = xs[i];
            m1y = ys[i];
          }
          if (m2y < ys[i]) {
            m2x = xs[i];
            m2y = ys[i];
          }
        }
      }
    }
  }
  return [m1x, m1y, m2x, m2y];
}

/// 过 A 点垂直于 BC 的直线：输出 A 点与垂足两点。
List<double>? _vpl(List<double> v) {
  if (v.length != 6) return null;
  final ax = v[0], ay = v[1];
  final m = _vtl(v);
  if (m == null) return null;
  var mx = m[0], my = m[1];
  if (mx == ax && my == ay) {
    final g = _lgw([v[2], v[3], v[4], v[5]]);
    if (g == null) return null;
    final a = g[0] + 90;
    mx = ax + 10 * math.cos(a * math.pi / 180);
    my = ay + 10 * math.sin(a * math.pi / 180);
  }
  return [ax, ay, mx, my];
}

/// 直线 AB 与圆 C（半径 r，可选 select 选点）交点。
List<double>? _clp(List<double> v) {
  if (v.length != 7 && v.length != 8) return null;
  final ax = v[0], ay = v[1], bx = v[2], by = v[3];
  final cx = v[4], cy = v[5], dr = v[6];
  final select = v.length == 8 ? v[7] : 0.0;
  final midX = (ax + bx) / 2, midY = (ay + by) / 2;
  double fx, fy;
  if (ax == bx) {
    if ((bx - cx).abs() > dr.abs()) return null;
    if ((bx - cx).abs() == dr.abs()) {
      fx = bx;
      fy = cy;
    } else {
      final y0 = cy + math.sqrt(dr * dr - (ax - cx) * (ax - cx));
      final y1 = cy - math.sqrt(dr * dr - (ax - cx) * (ax - cx));
      final dis1 = _dst([ax, y0, midX, midY])?[0] ?? 0.0;
      final dis2 = _dst([bx, y1, midX, midY])?[0] ?? 0.0;
      final takeFirst = (select == 1 && dis1 > dis2) ||
          (select == 0 && dis1 <= dis2);
      fx = takeFirst ? ax : bx;
      fy = takeFirst ? y0 : y1;
    }
  } else {
    final k1 = (by - ay) / (bx - ax);
    final b1 = ay - (by - ay) * ax / (bx - ax);
    final a = 1 + k1 * k1;
    final b = 2 * b1 * k1 - 2 * cx - 2 * k1 * cy;
    final c = cx * cx + b1 * b1 - 2 * b1 * cy + cy * cy - dr * dr;
    final sqr = b * b - 4 * a * c;
    if (sqr > 0) {
      final x0 = (-b - math.sqrt(sqr)) / (2 * a);
      final x1 = (-b + math.sqrt(sqr)) / (2 * a);
      final y0 = x0 * k1 + b1;
      final y1 = x1 * k1 + b1;
      final dis1 = _dst([x0, y0, midX, midY])?[0] ?? 0.0;
      final dis2 = _dst([x1, y1, midX, midY])?[0] ?? 0.0;
      final takeFirst = (select == 1 && dis1 > dis2) ||
          (select == 0 && dis1 <= dis2);
      fx = takeFirst ? x0 : x1;
      fy = takeFirst ? y0 : y1;
    } else if (sqr == 0) {
      fx = -b / (2 * a);
      fy = fx * k1 + b1;
    } else {
      return null;
    }
  }
  return [fx, fy];
}

/// 直线 AB 沿法向平移 distance 距离，输出平移后直线两点（照抄四象限分支）。
List<double>? _trl(List<double> v) {
  if (v.length != 5) return null;
  final ax = v[0], ay = v[1], bx = v[2], by = v[3];
  final distance = v[4];
  final angle = math.atan2(ax - bx, by - ay);
  double cx, cy, dx, dy;
  if (angle <= math.pi / 2 && angle >= 0) {
    cx = ax + (math.cos(angle) * distance).abs();
    cy = ay + (math.sin(angle) * distance).abs();
    dx = bx + (math.cos(angle) * distance).abs();
    dy = by + (math.sin(angle) * distance).abs();
    if (distance < 0) {
      cx = ax - (math.cos(angle) * distance).abs();
      cy = ay - (math.sin(angle) * distance).abs();
      dx = bx - (math.cos(angle) * distance).abs();
      dy = by - (math.sin(angle) * distance).abs();
    }
  } else if (angle > math.pi / 2 && angle <= math.pi) {
    cx = ax - (math.sin(angle - math.pi / 2) * distance).abs();
    cy = ay + (math.cos(angle - math.pi / 2) * distance).abs();
    dx = bx - (math.sin(angle - math.pi / 2) * distance).abs();
    dy = by + (math.cos(angle - math.pi / 2) * distance).abs();
    if (distance < 0) {
      cx = ax + (math.sin(angle - math.pi / 2) * distance).abs();
      cy = ay - (math.cos(angle - math.pi / 2) * distance).abs();
      dx = bx + (math.sin(angle - math.pi / 2) * distance).abs();
      dy = by - (math.cos(angle - math.pi / 2) * distance).abs();
    }
  } else if (angle >= -math.pi / 2 && angle < 0) {
    cx = ax + (math.cos(angle) * distance).abs();
    cy = ay - (math.sin(angle) * distance).abs();
    dx = bx + (math.cos(angle) * distance).abs();
    dy = by - (math.sin(angle) * distance).abs();
    if (distance < 0) {
      cx = ax - (math.cos(angle) * distance).abs();
      cy = ay + (math.sin(angle) * distance).abs();
      dx = bx - (math.cos(angle) * distance).abs();
      dy = by + (math.sin(angle) * distance).abs();
    }
  } else {
    cx = ax - (math.sin(angle + math.pi / 2) * distance).abs();
    cy = ay - (math.cos(angle + math.pi / 2) * distance).abs();
    dx = bx - (math.sin(angle + math.pi / 2) * distance).abs();
    dy = by - (math.cos(angle + math.pi / 2) * distance).abs();
    if (distance < 0) {
      cx = ax + (math.sin(angle + math.pi / 2) * distance).abs();
      cy = ay + (math.cos(angle + math.pi / 2) * distance).abs();
      dx = bx + (math.sin(angle + math.pi / 2) * distance).abs();
      dy = by + (math.cos(angle + math.pi / 2) * distance).abs();
    }
  }
  return [cx, cy, dx, dy];
}

/// 函数名（3 字符）→ 实现（对齐 dscam cal.cpp 函数表）。
const Map<String, CalFn> _calFuncs = {
  'lgx': _lgx,
  'lgy': _lgy,
  'lgw': _lgw,
  'abs': _abs,
  'max': _max,
  'min': _min,
  'lst': _lst,
  'dis': _dis,
  'dst': _dst,
  'agl': _agl,
  'csp': _csp,
  'vtl': _vtl,
  'ftl': _ftl,
  'mdp': _mdp,
  'mdl': _mdl,
  'vpl': _vpl,
  'clp': _clp,
  'trl': _trl,
};

/// OUT_DELTA 输出行校验：公式每行输出须为 [r,c,a] 或 [r,c,a,n]。
bool outDeltaRowValid(List<double> row) =>
    row.length == 3 || row.length == 4;
