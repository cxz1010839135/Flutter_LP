import 'dart:math' as math;
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_application_1/features/vision/vision_roi.dart';
import 'package:flutter_application_1/features/vision/vision_step_model.dart';

void main() {
  group('VisionStepModel', () {
    test('ensureImageStep 保证首节点为图像采集', () {
      final m = VisionStepModel();
      m.ensureImageStep();
      m.ensureImageStep(); // 幂等
      expect(m.steps.length, 1);
      expect(m.steps.first.type, VisionStepType.getImage);
    });

    test('addStep 追加顺序并选中', () {
      final m = VisionStepModel()..ensureImageStep();
      m.addStep(VisionStepType.outDelta);
      m.addStep(VisionStepType.shapeModel);
      expect(m.steps.length, 3);
      expect(m.steps[1].type, VisionStepType.outDelta);
      expect(m.steps[2].type, VisionStepType.shapeModel);
      expect(m.selectedStepId, m.steps[2].id);
    });

    test('addStepFromRoi 按工具映射类型并绑定 ROI', () {
      final m = VisionStepModel()..ensureImageStep();
      final roi = VisionRoiShape(
        id: 'r1',
        type: VisionRoiType.rect,
        p1: const Offset(10, 10),
        p2: const Offset(60, 60),
      );
      final s = m.addStepFromRoi(VisionToolMode.rect, roi);
      expect(s, isNotNull);
      expect(s!.type, VisionStepType.shapeModel);
      expect(s.roi, same(roi));
      expect(m.steps.first.type, VisionStepType.getImage);
    });

    test('removeStep 清理选中态', () {
      final m = VisionStepModel()..ensureImageStep();
      final s = m.addStep(VisionStepType.outDelta);
      m.select(s.id);
      m.removeStep(s.id);
      expect(m.selectedStepId, isNull);
      expect(m.steps.length, 1);
    });

    test('默认参数对齐 dscam in_para（模板/找线/找圆/输出）', () {
      final shape = VisionStep(id: 'a', type: VisionStepType.shapeModel);
      // dscam FindParams：angleStart=-180、angleExtent=360、minScore=0.6、numMatches=1
      expect(shape.params['startagl'], -180);
      expect(shape.params['extentagl'], 360);
      expect(shape.params['minScore'], 0.6);
      expect(shape.params['maxNum'], 1);

      final line = VisionStep(id: 'l', type: VisionStepType.fitLine);
      // dscam FindLine：cut=2、width=2、threshold=30、transition=0、select=0、maxdis=0
      expect(line.params['cut'], 2);
      expect(line.params['width'], 2);
      expect(line.params['threshold'], 30);
      expect(line.params['transition'], 0);
      expect(line.params['select'], 0);
      expect(line.params['maxdis'], 0);

      final circle = VisionStep(id: 'c', type: VisionStepType.fitCircle);
      // dscam FindCircle：len1=20、cut=5、len2=2、threshold=15、serchdir=0 …
      expect(circle.params['len1'], 20);
      expect(circle.params['cut'], 5);
      expect(circle.params['len2'], 2);
      expect(circle.params['threshold'], 15);
      expect(circle.params['startagl'], 0);
      expect(circle.params['extentagl'], 0);
      expect(circle.params['serchdir'], 0);

      final out = VisionStep(id: 'o', type: VisionStepType.outDelta);
      // dscam OUT_DELTA in_para[1..3]：offsetx/offsety/offseta（像素侧）
      expect(out.params.containsKey('offsetx'), isTrue);
      expect(out.params.containsKey('offsety'), isTrue);
      expect(out.params.containsKey('offseta'), isTrue);
    });

    test('参数标签与枚举选项对齐 dscam', () {
      final lineLabels = stepParamLabels(VisionStepType.fitLine);
      expect(lineLabels['cut'], '步长(px)');
      expect(lineLabels['transition'], '过渡');
      final lineEnums = stepParamEnums(VisionStepType.fitLine);
      expect(lineEnums['transition']![0], '全部');
      expect(lineEnums['transition']![1], '由黑到白');
      expect(lineEnums['select']![0], '最强');
      final circleEnums = stepParamEnums(VisionStepType.fitCircle);
      expect(circleEnums['serchdir']![0], '由内到外');
      expect(circleEnums['serchdir']![1], '由外到内');
      expect(stepParamEnums(VisionStepType.shapeModel), isEmpty);
    });
  });

  group('VisionStep 序列化', () {
    test('toJson/fromJson 往返保留类型/ROI/参数（rect2 卡尺）', () {
      final roi = VisionRoiShape(
        id: 'r1',
        type: VisionRoiType.rect2,
        p1: const Offset(1.5, 2.5),
        phi: 30,
        len1: 50,
        len2: 20,
      );
      final s = VisionStep(id: 's1', type: VisionStepType.fitLine, roi: roi);
      final r = VisionStep.fromJson(s.toJson());
      expect(r.id, s.id);
      expect(r.type, VisionStepType.fitLine);
      expect(r.roi, isNotNull);
      expect(r.roi!.type, VisionRoiType.rect2);
      expect(r.roi!.p1.dx, 1.5);
      expect(r.roi!.phi, 30);
      expect(r.roi!.len1, 50);
      expect(r.roi!.len2, 20);
      expect(r.params['cut'], s.params['cut']);
    });

    test('circle ROI 序列化往返保留圆心与半径', () {
      final roi = VisionRoiShape(
        id: 'c1',
        type: VisionRoiType.circle,
        p1: const Offset(100, 80),
        len1: 42,
      );
      final r = VisionStep.fromJson(
        VisionStep(id: 's2', type: VisionStepType.fitCircle, roi: roi).toJson(),
      );
      expect(r.roi!.type, VisionRoiType.circle);
      expect(r.roi!.p1.dy, 80);
      expect(r.roi!.len1, 42);
    });

    test('无 ROI 步骤序列化往返', () {
      final s = VisionStep(id: 's3', type: VisionStepType.outDelta);
      final r = VisionStep.fromJson(s.toJson());
      expect(r.roi, isNull);
      expect(r.type, VisionStepType.outDelta);
    });
  });

  group('VisionRoiShape', () {
    test('rect contains 与手柄', () {
      final roi = VisionRoiShape(
        id: 'r',
        type: VisionRoiType.rect,
        p1: const Offset(0, 0),
        p2: const Offset(100, 100),
      );
      expect(roi.contains(const Offset(50, 50)), isTrue);
      expect(roi.contains(const Offset(200, 50)), isFalse);
      expect(roi.handles().length, 4);
    });

    test('rect2 contains 基于旋转矩形局部坐标', () {
      // 中心 (100,100)，phi=0，主轴半长 50（列方向），次轴半长 20（行方向）
      final roi = VisionRoiShape(
        id: 'r2',
        type: VisionRoiType.rect2,
        p1: const Offset(100, 100),
        len1: 50,
        len2: 20,
      );
      expect(roi.contains(const Offset(140, 110)), isTrue);
      expect(roi.contains(const Offset(160, 100)), isFalse);
      // 旋转 90°（phi 语义：主轴指向 row 减小方向，即屏幕向上）
      roi.phi = 90;
      // 主轴现在垂直（向上），次轴水平
      expect(roi.contains(const Offset(100, 60)), isTrue); // 主轴末端
      expect(roi.contains(const Offset(115, 100)), isTrue); // 次轴内
      expect(roi.contains(const Offset(140, 100)), isFalse); // 超出次轴半长
      expect(roi.handles().length, 2);
    });

    test('rect2 setHandle 主轴端 = 旋转 + 改 len1', () {
      final roi = VisionRoiShape(
        id: 'r2',
        type: VisionRoiType.rect2,
        p1: const Offset(100, 100),
        len1: 40,
        len2: 10,
      );
      // 向右上方拖主轴端（dx=30, dy=-40）→ phi=atan2(40,30)≈53.13°
      roi.setHandle(0, const Offset(130, 60));
      expect(roi.len1, closeTo(50, 0.01));
      expect(roi.phi, closeTo(53.130, 0.01));
    });

    test('rect2 setHandle 次轴端 = 改 len2', () {
      final roi = VisionRoiShape(
        id: 'r2',
        type: VisionRoiType.rect2,
        p1: const Offset(100, 100),
        phi: 30,
        len1: 40,
        len2: 10,
      );
      roi.setHandle(1, const Offset(100, 130));
      expect(roi.len2, closeTo(30, 0.01));
      expect(roi.phi, 30); // phi 不变
      expect(roi.len1, 40);
    });

    test('circle contains 与 setHandle 半径', () {
      final roi = VisionRoiShape(
        id: 'c',
        type: VisionRoiType.circle,
        p1: const Offset(100, 100),
        len1: 30,
      );
      expect(roi.contains(const Offset(120, 100)), isTrue);
      expect(roi.contains(const Offset(160, 100)), isFalse);
      expect(roi.handles().length, 1);
      roi.setHandle(0, const Offset(170, 100));
      expect(roi.len1, closeTo(70, 0.01));
    });

    test('rect2 几何：rect2Corners/rect2Bounds/主轴线段', () {
      final roi = VisionRoiShape(
        id: 'r2',
        type: VisionRoiType.rect2,
        p1: const Offset(100, 100),
        len1: 50,
        len2: 20,
      );
      final cs = roi.rect2Corners();
      expect(cs.length, 4);
      expect(cs[0], const Offset(50, 80)); // -du -dv
      expect(cs[2], const Offset(150, 120));
      expect(roi.rect2Bounds, const Rect.fromLTRB(50, 80, 150, 120));
      final (a, b) = roi.rect2AxisSegment;
      expect(a, const Offset(50, 100));
      expect(b, const Offset(150, 100));
    });

    test('rect2 角度语义与 dscam phi=atan2(-dr,dc) 一致', () {
      final roi = VisionRoiShape(
        id: 'r2',
        type: VisionRoiType.rect2,
        p1: Offset.zero,
      );
      // 向右上拖（dx=1, dy=-1）→ phi=45°，主轴方向应指向右上
      roi.phi = 45;
      final dir = roi.axisDir;
      expect(dir.dx, closeTo(math.cos(math.pi / 4), 1e-9));
      expect(dir.dy, closeTo(-math.sin(math.pi / 4), 1e-9));
    });

    test('setHandle 规范化对角点（rect）', () {
      final roi = VisionRoiShape(
        id: 'r',
        type: VisionRoiType.rect,
        p1: const Offset(0, 0),
        p2: const Offset(100, 100),
      );
      roi.setHandle(3, const Offset(20, 30)); // 右下角拖到左上方向
      expect(roi.p1.dx, 0);
      expect(roi.p1.dy, 0);
    });
  });
}
