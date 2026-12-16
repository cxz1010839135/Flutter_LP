import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_application_1/features/vision/vision_calib.dart';

void main() {
  group('coordinateRotation', () {
    test('0 度不旋转', () {
      final r = coordinateRotation(3, 4, 0);
      expect(r.x, closeTo(3, 1e-9));
      expect(r.y, closeTo(4, 1e-9));
    });

    test('90 度旋转：x→y', () {
      final r = coordinateRotation(1, 0, 90);
      expect(r.x, closeTo(0, 1e-9));
      expect(r.y, closeTo(1, 1e-9));
    });

    test('与手算一致（30 度）', () {
      final r = coordinateRotation(10, 0, 30);
      expect(r.x, closeTo(10 * 0.8660254, 1e-4));
      expect(r.y, closeTo(10 * 0.5, 1e-4));
    });
  });

  group('pixelToWorld（对齐 dscam rowcolaglToWorld）', () {
    test('图像中心 → 世界原点', () {
      final w = pixelToWorld(
        row: 500,
        col: 640,
        angleDeg: 0,
        imageWid: 1280,
        imageHei: 1000,
        camPixelMm: 0.1,
      );
      expect(w.x, closeTo(0, 1e-9));
      expect(w.y, closeTo(0, 1e-9));
      expect(w.a, 0);
    });

    test('像素→毫米比例（x1 = -(0.5W - col) * mm/px）', () {
      // col = 0（最左列）→ x1 = -(640)*0.1 = -64mm
      final w = pixelToWorld(
        row: 500,
        col: 0,
        angleDeg: 45,
        imageWid: 1280,
        imageHei: 1000,
        camPixelMm: 0.1,
      );
      expect(w.x, closeTo(-64, 1e-9));
      expect(w.y, closeTo(0, 1e-9));
      expect(w.a, 45);
    });

    test('标定角度旋转生效', () {
      // col = 768 → x1 = -(640-768)*0.1 = 12.8mm, y1=0；旋转 90° → x=0, y=12.8
      final w = pixelToWorld(
        row: 500,
        col: 768,
        angleDeg: 0,
        imageWid: 1280,
        imageHei: 1000,
        camPixelMm: 0.1,
        camCalibAgl: 90,
      );
      expect(w.x, closeTo(0, 1e-9));
      expect(w.y, closeTo(12.8, 1e-9));
    });

    test('offset 叠加 + 角度归一 ±180', () {
      final w = pixelToWorld(
        row: 0,
        col: 0,
        angleDeg: 190,
        imageWid: 1280,
        imageHei: 1000,
        camPixelMm: 0.1,
        offsetX: 1,
        offsetY: 2,
        offsetA: 10,
      );
      expect(w.x, closeTo(-64 + 1, 1e-9));
      expect(w.y, closeTo(50 + 2, 1e-9));
      expect(w.a, -160); // 190+10=200 → 200-360=-160
    });
  });

  group('fitLineFromPoints', () {
    test('水平点集 → 方向沿 x 轴', () {
      final pts = [
        const Offset(0, 5),
        const Offset(10, 5),
        const Offset(20, 5),
      ];
      final f = fitLineFromPoints(pts);
      expect(f.vy.abs(), closeTo(0, 1e-6));
      expect(f.vx.abs(), closeTo(1, 1e-6));
      expect(f.y0, closeTo(5, 1e-9));
    });

    test('点数不足抛 ArgumentError', () {
      expect(
        () => fitLineFromPoints([const Offset(0, 0)]),
        throwsArgumentError,
      );
    });
  });

  group('fitCircleFromPoints（Kasa）', () {
    test('理想圆点集恢复圆心半径', () {
      final pts = <Offset>[
        for (var i = 0; i < 36; i++)
          Offset(
            100 + 40 * math.cos(i * math.pi / 18),
            50 + 40 * math.sin(i * math.pi / 18),
          ),
      ];
      final c = fitCircleFromPoints(pts);
      expect(c.cx, closeTo(100, 1e-6));
      expect(c.cy, closeTo(50, 1e-6));
      expect(c.r, closeTo(40, 1e-6));
    });

    test('含噪声点集仍在容差内', () {
      final rng = math.Random(42);
      final pts = <Offset>[
        for (var i = 0; i < 36; i++)
          Offset(
            100 + 40 * math.cos(i * math.pi / 18) +
                (rng.nextDouble() - 0.5) * 0.5,
            50 + 40 * math.sin(i * math.pi / 18) +
                (rng.nextDouble() - 0.5) * 0.5,
          ),
      ];
      final c = fitCircleFromPoints(pts);
      expect(c.cx, closeTo(100, 0.1));
      expect(c.cy, closeTo(50, 0.1));
      expect(c.r, closeTo(40, 0.1));
    });

    test('点数不足抛 ArgumentError', () {
      expect(
        () => fitCircleFromPoints([const Offset(0, 0), const Offset(1, 1)]),
        throwsArgumentError,
      );
    });
  });
}
