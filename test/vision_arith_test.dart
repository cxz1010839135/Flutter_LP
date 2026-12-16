import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_application_1/features/vision/vision_arith.dart';
import 'package:flutter_application_1/features/vision/vision_calib.dart';

void main() {
  // cube[1]：两个「产品」，每个 outdata=[x,y,angle,score]
  final cube = <List<List<double>>>[
    [],
    [
      [10, 20, 90, 0.9],
      [30, 40, 60, 0.8],
    ],
  ];

  group('cmdToVal 分词与运算', () {
    test('纯数字四则运算（dscam 从左到右无优先级）', () {
      expect(cmdToVal('2 + 3*4', cube), [
        [20], // 左结合：(2+3)*4
      ]);
      expect(cmdToVal('(2+3)/2', cube), [
        [2.5],
      ]);
      expect(cmdToVal('-3+5', cube), [
        [2],
      ]);
    });

    test('V行 / V行.位 引用', () {
      expect(cmdToVal('V1', cube), cube[1]);
      expect(cmdToVal('V1.0', cube), [
        [10],
        [30],
      ]);
      expect(cmdToVal('V1.1', cube), [
        [20],
        [40],
      ]);
      expect(cmdToVal('V1.9', cube), isNull); // 位越界
      expect(cmdToVal('V9', cube), isNull); // 行越界
      expect(cmdToVal('V1.x', cube), isNull);
    });

    test('; 拼接（公式取 row/col/angle/score 组成一行）', () {
      expect(cmdToVal('V1.0;V1.1;V1.2;V1.3', cube), [
        [10, 20, 90, 0.9],
        [30, 40, 60, 0.8],
      ]);
    });

    test('四则运算逐行逐元素（行数必须一致，对齐 dscam）', () {
      // dscam 合并前检查所有词组行数一致：数字=1行，V1.0=2行 → 整体失败
      expect(cmdToVal('V1.0+1', cube), isNull);
      expect(cmdToVal('V1.0-V1.1', cube), [
        [-10],
        [-10],
      ]);
      expect(cmdToVal('V1.0/0', cube), isNull);
    });

    test('词组数必须为奇数', () {
      expect(cmdToVal('1+2+', cube), isNull);
      expect(cmdToVal('1 2', cube), isNull);
      expect(cmdToVal('', cube), isNull);
    });

    test('abs/max/min', () {
      expect(cmdToVal('abs(-2)', cube), [
        [2],
      ]);
      expect(cmdToVal('max(V1.0;V1.1)', cube), [
        [20],
        [40],
      ]);
      expect(cmdToVal('min(3;1;2)', cube), [
        [1],
      ]);
    });
  });

  group('cal 函数（对齐 dscam cal.cpp）', () {
    test('lgx/lgy/lgw', () {
      // 直线 (0,0)-(1,1)：与 X 夹角 45，与 Y 夹角 45
      expect(cmdToVal('lgx(0;0;1;1)', cube), [
        [closeTo(45, 1e-9)],
      ]);
      expect(cmdToVal('lgy(0;0;1;1)', cube), [
        [closeTo(45, 1e-9)],
      ]);
      expect(cmdToVal('lgw(0;0;1;1)', cube), [
        [closeTo(45, 1e-9)],
      ]);
      // (0,0)-(1,-1)：lgx=45，lgy=135 → lgw=360-45=315
      expect(cmdToVal('lgw(0;0;1;-1)', cube), [
        [closeTo(315, 1e-9)],
      ]);
    });

    test('dst/mdp/csp/vtl', () {
      expect(cmdToVal('dst(0;0;3;4)', cube), [
        [5],
      ]);
      expect(cmdToVal('mdp(0;0;4;2)', cube), [
        [2, 1],
      ]);
      // x=1 与 y=2x 交点
      expect(cmdToVal('csp(1;0;1;10;0;0;5;10)', cube), [
        [1, 2],
      ]);
      // 点 (3,3) 到直线 x 轴的垂足 = (3,0)
      expect(cmdToVal('vtl(3;3;0;0;5;0)', cube), [
        [3, 0],
      ]);
    });

    test('dis 符号距离', () {
      // A=(0,0)，直线 B=(0,1)-C=(1,0)（x+y=1）：A 在负侧 → -0.7071
      final d = cmdToVal('dis(0;0;0;1;1;0)', cube)![0][0];
      expect(d, closeTo(-1 / math.sqrt(2), 1e-6));
    });

    test('ftl 最小二乘拟合', () {
      expect(cmdToVal('ftl(0;0;1;2;2;4)', cube), [
        [0, 0, 2, 4],
      ]);
    });

    test('agl 两线夹角', () {
      expect(cmdToVal('agl(0;0;1;0;0;0;0;1)', cube), [
        [90],
      ]);
    });

    test('clp 直线与圆交点', () {
      // 圆心 (0,0) 半径 2；直线 y=0 从 (-10,0) 到 (10,0)
      // select=0：取距中点 (0,0) 较近者 → 两交点等距，取 x0=-2（dis1<=dis2）
      expect(cmdToVal('clp(-10;0;10;0;0;0;2)', cube), [
        [-2, 0],
      ]);
      // select=1 取远者 → +2
      expect(cmdToVal('clp(-10;0;10;0;0;0;2;1)', cube), [
        [2, 0],
      ]);
    });

    test('trl 平移直线（照抄 dscam 四象限分支）', () {
      // AB=(0,0)-(10,0) 沿 +x，distance=5
      // angle=atan2(0-10,0-0)=-π/2 → [-π/2,0) 分支：cx=ax+0, cy=ay-5
      final t = cmdToVal('trl(0;0;10;0;5)', cube)!;
      expect(t[0][0], closeTo(0, 1e-9));
      expect(t[0][1], closeTo(-5, 1e-9));
      expect(t[0][2], closeTo(10, 1e-9));
      expect(t[0][3], closeTo(-5, 1e-9));
    });
  });

  group('OUT_DELTA offset 补偿与 rcan_to_world', () {
    test('applyOutDeltaOffset（对齐 dscam：offset 加在像素 row/col 并随 pa 旋转）', () {
      // pa=90°：addX = 10*cos90 - 20*sin90 = -20；addY = 10*sin90 + 20*cos90 = 10
      final t = applyOutDeltaOffset(
        row: 100,
        col: 200,
        agl: 90,
        offsetx: 10,
        offsety: 20,
        offseta: 5,
      );
      expect(t.row, closeTo(80, 1e-9));
      expect(t.col, closeTo(210, 1e-9));
      expect(t.agl, closeTo(95, 1e-9));
    });

    test('transformRoiPoint（跟随刚体变换，照抄 dscam transformPoint）', () {
      // 位姿 (100,200,90°)：orig(row=10,col=0) →
      // baseRow = 100 + cos90*10 - sin90*0 = 100
      // baseCol = 200 + sin90*10 + cos90*0 = 210
      final t = transformRoiPoint(
        row: 10,
        col: 0,
        phiDeg: 30,
        poseRow: 100,
        poseCol: 200,
        poseAglDeg: 90,
      );
      expect(t.row, closeTo(100, 1e-9));
      expect(t.col, closeTo(210, 1e-9));
      expect(t.phiDeg, closeTo(120, 1e-9));
    });

    test('transformRoiPoint 零位姿恒等', () {
      final t = transformRoiPoint(
        row: 10,
        col: 20,
        phiDeg: 45,
        poseRow: 0,
        poseCol: 0,
        poseAglDeg: 0,
      );
      expect(t.row, 10);
      expect(t.col, 20);
      expect(t.phiDeg, 45);
    });

    test('rcanToWorld → pixelToWorld 数值一致', () {
      // 600x400 图像，中心 (300,200)；camPixelMm=0.1
      final rcan = [
        <double>[200, 300, 0, 1],
      ];
      final xyan = rcanToWorld(rcan,
          imageWid: 600, imageHei: 400, camPixelMm: 0.1);
      // x1 = -(300-300)*0.1 = 0；y1 = (200-200)*0.1 = 0
      expect(xyan.length, 1);
      expect(xyan[0][0], 0);
      expect(xyan[0][1], 0);
      expect(xyan[0][2], 0);
      expect(xyan[0][3], 1);
    });

    test('outDeltaRowValid', () {
      expect(outDeltaRowValid([1, 2, 3]), isTrue);
      expect(outDeltaRowValid([1, 2, 3, 0]), isTrue);
      expect(outDeltaRowValid([1, 2]), isFalse);
      expect(outDeltaRowValid([1, 2, 3, 4, 5]), isFalse);
    });
  });
}
