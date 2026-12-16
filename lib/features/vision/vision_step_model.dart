import 'package:flutter/foundation.dart';

import 'vision_roi.dart';

/// 处理步骤类型（对齐 dscam flowType：CAL_ARITH/GET_IMAGE/SHAPE_MODEL/
/// FIT_LINE/FIT_CIRCLE/OUT_DELTA）。
enum VisionStepType { getImage, calArith, shapeModel, fitLine, fitCircle, outDelta }

extension VisionStepTypeInfo on VisionStepType {
  String get label => switch (this) {
        VisionStepType.getImage => '图像采集',
        VisionStepType.calArith => '公式计算',
        VisionStepType.shapeModel => '模板匹配',
        VisionStepType.fitLine => '找直线',
        VisionStepType.fitCircle => '找圆',
        VisionStepType.outDelta => '输出结果',
      };

  /// 该步骤是否需要绑定 ROI
  bool get needsRoi => switch (this) {
        VisionStepType.shapeModel ||
        VisionStepType.fitLine ||
        VisionStepType.fitCircle =>
          true,
        _ => false,
      };

  /// 画布框选工具 → 对应步骤类型（null 表示不直接生成步骤）
  static VisionStepType? fromTool(VisionToolMode tool) => switch (tool) {
        VisionToolMode.rect => VisionStepType.shapeModel,
        VisionToolMode.rect2 => VisionStepType.fitLine,
        VisionToolMode.circle => VisionStepType.fitCircle,
        VisionToolMode.select => null,
      };
}

/// 每类步骤的默认参数。
///
/// 键名与默认值对齐 dscam 各算法 in_para（上位机框选后按此顺序发给下位机）：
/// - 模板匹配 in_para[6..9]：startAgl/extentAgl/minScore/maxNum
///   （dscam FindParams：angleStart=-180、angleExtent=360、minScore=0.6、numMatches=1）
/// - 找直线 in_para[7..13]：cut/width/threshold/transition/select/maxdis/display
///   （dscam FindLine::MeasureParams/FitParams 默认；[1]跟随 follow=-1 不跟随）
/// - 找圆 in_para[5..15]：len1/cut/len2/threshold/transition/select/
///   startagl/extentagl/maxdis/serchdir/display
/// - 输出 in_para[1..3]：offsetx/offsety/offseta（dscam OUT_DELTA，像素侧补偿）
/// ROI 几何（row/col/phi/len1/len2/radius）由框选结果决定，不在参数表中。
Map<String, double> defaultStepParams(VisionStepType type) => switch (type) {
      VisionStepType.getImage => const {},
      VisionStepType.calArith => const {},
      VisionStepType.shapeModel => const {
          'startagl': -180, // 起始角度(°)
          'extentagl': 360, // 增量角度(°)
          'minScore': 0.6, // 最小得分
          'maxNum': 1, // 最大目标数
          'display': 1, // 显示
        },
      VisionStepType.fitLine => const {
          'follow': -1, // 跟随：-1=不跟随，>=0 跟随该序号步骤的每个匹配
          'cut': 2, // 步长(px)
          'width': 2, // 步宽(px)
          'threshold': 30, // 阈值
          'transition': 0, // 过渡 0全部/1由黑到白/2由白到黑
          'select': 0, // 选择 0最强/1第一条/2最后
          'maxdis': 0, // 最大偏差
          'display': 1, // 显示
        },
      VisionStepType.fitCircle => const {
          'follow': -1, // 跟随
          'len1': 20, // 区域宽度（径向搜索半带宽 px）
          'cut': 5, // 步长(°)
          'len2': 2, // 步宽(px)
          'threshold': 15, // 阈值
          'transition': 0, // 过渡
          'select': 0, // 选择
          'startagl': 0, // 起始角度(°)
          'extentagl': 0, // 增量角度(°)，0=整圆
          'maxdis': 0, // 最大偏差
          'serchdir': 0, // 查找方向 0由内到外/1由外到内
          'display': 1, // 显示
        },
      VisionStepType.outDelta => const {
          'offsetx': 0, // X补偿(行方向 px)
          'offsety': 0, // Y补偿(列方向 px)
          'offseta': 0, // A补偿(°)
        },
    };

/// 每类步骤参数的中文标签（右栏编辑用）。
Map<String, String> stepParamLabels(VisionStepType type) => switch (type) {
      VisionStepType.shapeModel => const {
          'startagl': '起始角度(°)',
          'extentagl': '增量角度(°)',
          'minScore': '最小得分',
          'maxNum': '最大数量',
          'display': '显示',
        },
      VisionStepType.fitLine => const {
          'follow': '跟随',
          'cut': '步长(px)',
          'width': '步宽(px)',
          'threshold': '阈值',
          'transition': '过渡',
          'select': '选择',
          'maxdis': '最大偏差',
          'display': '显示',
        },
      VisionStepType.fitCircle => const {
          'follow': '跟随',
          'len1': '区域宽度(px)',
          'cut': '步长(°)',
          'len2': '步宽(px)',
          'threshold': '阈值',
          'transition': '过渡',
          'select': '选择',
          'startagl': '起始角度(°)',
          'extentagl': '增量角度(°)',
          'maxdis': '最大偏差',
          'serchdir': '查找方向',
          'display': '显示',
        },
      VisionStepType.outDelta => const {
          'offsetx': 'X补偿(px)',
          'offsety': 'Y补偿(px)',
          'offseta': 'A补偿(°)',
        },
      VisionStepType.getImage || VisionStepType.calArith => const {},
    };

/// 枚举参数取值含义（右栏用下拉框编辑，键对齐 dscam in_para 取值）。
/// 注意：double 不能作 const map 键，返回运行时构造的映射。
Map<String, Map<double, String>> stepParamEnums(VisionStepType type) {
  switch (type) {
    case VisionStepType.fitLine || VisionStepType.fitCircle:
      return {
        'transition': {0: '全部', 1: '由黑到白', 2: '由白到黑'},
        'select': {0: '最强', 1: '第一条', 2: '最后一条'},
        'serchdir': {0: '由内到外', 1: '由外到内'},
      };
    default:
      return const {};
  }
}

/// 模板匹配单目标结果（对齐 dscam out_res：[row, col, angle(°), score]）。
class MatchResult {
  const MatchResult(this.row, this.col, this.angle, this.score);

  final double row;
  final double col;
  final double angle;
  final double score;
}

/// 找直线结果（对齐 dscam out_res：[rowBegin, colBegin, rowEnd, colEnd]）。
class LineResult {
  const LineResult(
    this.rowBegin,
    this.colBegin,
    this.rowEnd,
    this.colEnd,
    this.pointCount,
  );

  final double rowBegin;
  final double colBegin;
  final double rowEnd;
  final double colEnd;
  final int pointCount;
}

/// 找圆结果（对齐 dscam out_res：[row, col, radius]）。
class CircleResult {
  const CircleResult(this.row, this.col, this.radius, this.pointCount);

  final double row;
  final double col;
  final double radius;
  final int pointCount;
}

/// 一个步骤的执行结果。
class VisionStepResult {
  List<MatchResult> matches = const [];
  List<LineResult> lines = const [];
  List<CircleResult> circles = const [];

  /// dscam mesure_out[m].outdata：每产品一行数值（各算法统一输出形式）。
  /// 模板匹配=[row,col,angle,score]；找线=[rowBegin,colBegin,rowEnd,colEnd]；
  /// 找圆=[row,col,radius]；公式计算/输出=公式结果。
  List<List<double>> outdata = const [];

  /// 输出步骤的 global_rcan：每行 [row,col,agl(°),n(0=OK/1=NG)]。
  List<List<double>> rcan = const [];

  /// 输出步骤的 rcan_to_world 结果：每行 [x,y,a(°),n]（世界坐标 mm）。
  List<List<double>> xyan = const [];

  /// 输出步骤的汇总文本（世界坐标结果）
  List<String> outputs = const [];
  String? error;

  void clear() {
    matches = const [];
    lines = const [];
    circles = const [];
    outdata = const [];
    rcan = const [];
    xyan = const [];
    outputs = const [];
    error = null;
  }
}

/// 一个处理步骤。
class VisionStep {
  VisionStep({
    required this.id,
    required this.type,
    this.roi,
    Map<String, double>? params,
    this.instr = '',
  }) : params = params ?? defaultStepParams(type);

  final String id;
  final VisionStepType type;
  VisionRoiShape? roi;
  final Map<String, double> params;

  /// 计算公式（CAL_ARITH / OUT_DELTA 共用，dscam mesurePara 的 instr）。
  String instr;

  final VisionStepResult result = VisionStepResult();

  Map<String, Object> toJson() => <String, Object>{
        'id': id,
        'type': type.name,
        if (roi != null) 'roi': roi!.toJson(),
        'params': params,
        if (instr.isNotEmpty) 'instr': instr,
      };

  static VisionStep fromJson(Map<String, Object?> json) => VisionStep(
        id: json['id']! as String,
        type: VisionStepType.values.byName(json['type']! as String),
        roi: json['roi'] == null
            ? null
            : VisionRoiShape.fromJson(json['roi']! as Map<String, Object?>),
        params: (json['params'] as Map?)?.cast<String, double>(),
        instr: (json['instr'] as String?) ?? '',
      );
}

/// 全局标定参数（会话级，右栏可编辑）。
class VisionCalibParams {
  double camPixelMm = 0.1;
  double camCalibAgl = 0;
  double offsetX = 0;
  double offsetY = 0;
  double offsetA = 0;
}

/// 步骤列表状态模型：有序步骤 + 选中态 + 标定参数。
class VisionStepModel extends ChangeNotifier {
  final List<VisionStep> steps = [];
  final VisionCalibParams calib = VisionCalibParams();

  String? selectedStepId;
  VisionToolMode toolMode = VisionToolMode.select;

  int _seq = 0;
  String _nextId(String prefix) {
    _seq++;
    return '${prefix}_$_seq';
  }

  VisionStep? get selectedStep {
    for (final s in steps) {
      if (s.id == selectedStepId) return s;
    }
    return null;
  }

  bool get hasImageStep => steps.any((s) => s.type == VisionStepType.getImage);

  /// 确保首节点为「图像采集」。
  void ensureImageStep() {
    if (!hasImageStep) {
      steps.insert(
        0,
        VisionStep(id: _nextId('step'), type: VisionStepType.getImage),
      );
      notifyListeners();
    }
  }

  /// 新增步骤（追加到末尾；输出步骤在所有 ROI 步骤之后无特殊约束）。
  VisionStep addStep(VisionStepType type, {VisionRoiShape? roi}) {
    if (type == VisionStepType.getImage) {
      ensureImageStep();
      return steps.first;
    }
    final step = VisionStep(
      id: _nextId('step'),
      type: type,
      roi: roi,
    );
    steps.add(step);
    selectedStepId = step.id;
    notifyListeners();
    return step;
  }

  /// 画布框选完成 → 直接生成对应步骤并绑定 ROI。
  VisionStep? addStepFromRoi(VisionToolMode tool, VisionRoiShape roi) {
    final type = VisionStepTypeInfo.fromTool(tool);
    if (type == null) return null;
    ensureImageStep();
    return addStep(type, roi: roi);
  }

  void removeStep(String id) {
    steps.removeWhere((s) => s.id == id);
    if (selectedStepId == id) selectedStepId = null;
    notifyListeners();
  }

  void clearAll() {
    steps.clear();
    selectedStepId = null;
    notifyListeners();
  }

  void clearResults() {
    for (final s in steps) {
      s.result.clear();
    }
    notifyListeners();
  }

  void select(String? id) {
    if (selectedStepId == id) return;
    selectedStepId = id;
    notifyListeners();
  }

  void setTool(VisionToolMode mode) {
    if (toolMode == mode) return;
    toolMode = mode;
    notifyListeners();
  }

  /// 画布等外部直接改动 ROI 几何后触发界面刷新。
  void notifyChanged() => notifyListeners();

  void updateParam(VisionStep step, String key, double value) {
    step.params[key] = value;
    notifyListeners();
  }

  void updateCalib(void Function(VisionCalibParams) fn) {
    fn(calib);
    notifyListeners();
  }
}
