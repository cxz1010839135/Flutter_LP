import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:opencv_dart/opencv_dart.dart' as cv;

import '../../app/lp_robot_colors.dart';
import '../../app/widgets/lp_page_background.dart';
import '../../core/app_logger.dart';
import 'vision_arith.dart';
import 'vision_calib.dart';
import 'vision_matcher.dart';
import 'vision_roi.dart';
import 'vision_step_model.dart';
import 'widgets/vision_image_canvas.dart';

/// 视觉流程核心验证页（模仿 dscam 图像处理流程）：
/// 打开本地图片 → 框选 ROI 自动生成步骤 → 按顺序执行 → 画布叠加结果。
///
/// 下位机图像传输接口就绪后，仅需替换 [VisionProcessPageState._openImage]
/// 的图像来源（网络流），处理链不变。
class VisionProcessPage extends StatefulWidget {
  const VisionProcessPage({super.key, this.embedded = false});

  /// 嵌入视觉主页视口时不带页面背景与返回栏。
  final bool embedded;

  @override
  State<VisionProcessPage> createState() => VisionProcessPageState();
}

class VisionProcessPageState extends State<VisionProcessPage> {
  final VisionStepModel _model = VisionStepModel();
  final ScrollController _logScroll = ScrollController();
  final List<String> _logs = [];

  ui.Image? _displayImage;
  Uint8List? _imageBytes;
  bool _running = false;

  static const _panelWidth = 300.0;

  @override
  void initState() {
    super.initState();
    _model.ensureImageStep();
    _model.addListener(_onModelChanged);
  }

  @override
  void dispose() {
    _model.removeListener(_onModelChanged);
    _model.dispose();
    _logScroll.dispose();
    super.dispose();
  }

  void _onModelChanged() {
    if (mounted) setState(() {});
  }

  void _log(String msg, {bool error = false}) {
    setState(() {
      _logs.add('${error ? '✗' : '•'} $msg');
      if (_logs.length > 100) _logs.removeAt(0);
    });
    AppLogger.instance.logOperation('视觉验证：$msg');
    if (_logScroll.hasClients) {
      _logScroll.jumpTo(_logScroll.position.maxScrollExtent);
    }
  }

  Future<void> _openImage() async {
    const group = XTypeGroup(
      label: '图片',
      extensions: ['png', 'jpg', 'jpeg', 'bmp'],
    );
    final file = await openFile(acceptedTypeGroups: [group]);
    if (file == null) return;
    final bytes = await file.readAsBytes();
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      final fi = await codec.getNextFrame();
      codec.dispose();
      final old = _displayImage;
      setState(() {
        _displayImage = fi.image;
        _imageBytes = bytes;
      });
      old?.dispose();
      _model.ensureImageStep();
      _model.clearResults();
      _log('已加载图片：${file.name}（${fi.image.width}×${fi.image.height}）');
    } catch (e) {
      _log('图片加载失败：$e', error: true);
    }
  }

  Future<void> _runAll() async {
    final bytes = _imageBytes;
    if (bytes == null) {
      _log('请先打开图片', error: true);
      return;
    }
    if (_running) return;
    setState(() => _running = true);
    final sw = Stopwatch()..start();
    try {
      final bgr = VisionMatcher.decodeBgr(bytes);
      final gray = VisionMatcher.bgrToGray(bgr);
      try {
        _model.clearResults();
        final imgW = gray.cols;
        final imgH = gray.rows;
        for (final step in _model.steps) {
          try {
            _runStep(step, gray, imgW, imgH);
          } catch (e) {
            step.result.error = '$e';
            _log('${step.type.label} 执行失败：$e', error: true);
          }
        }
      } finally {
        gray.dispose();
        bgr.dispose();
      }
      sw.stop();
      _log('执行完成，耗时 ${sw.elapsedMilliseconds}ms');
    } catch (e) {
      _log('执行失败：$e', error: true);
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  void _runStep(
    VisionStep step,
    cv.Mat gray,
    int imgW,
    int imgH,
  ) {
    final p = step.params;
    switch (step.type) {
      case VisionStepType.getImage:
        break; // 图片已加载
      case VisionStepType.calArith:
        // dscam CAL_ARITH：cmdToVal(instr) → 每产品一行 out_res
        final rst = cmdToVal(step.instr, _outdataCube(step));
        if (rst == null) {
          step.result.error = '公式计算失败：${step.instr.isEmpty ? '公式为空' : step.instr}';
          _log(step.result.error!, error: true);
        } else {
          step.result.outdata = rst;
          _log('公式计算：${rst.length} 行，'
              '每行 ${rst.isEmpty ? 0 : rst.first.length} 个值');
        }
      case VisionStepType.shapeModel:
        final roi = step.roi;
        if (roi == null) throw Exception('未框选模板');
        final matches = VisionMatcher.matchTemplateRotated(
          gray: gray,
          templRoi: roi.bounds,
          angleStart: p['startagl'] ?? -180,
          angleExtent: p['extentagl'] ?? 360,
          scoreThreshold: p['minScore'] ?? 0.6,
          maxMatches: (p['maxNum'] ?? 1).round(),
        );
        step.result.matches = matches;
        // dscam out_res：每产品 [row, col, angle°, score]
        step.result.outdata = [
          for (final m in matches) [m.row, m.col, m.angle, m.score],
        ];
        _log('模板匹配：${matches.length} 个目标'
            '${matches.isNotEmpty ? '，最高得分 ${matches.first.score.toStringAsFixed(3)}' : ''}');
      case VisionStepType.fitLine:
        final roi = step.roi;
        if (roi == null) throw Exception('未框选卡尺线');
        // dscam 跟随：follow>=0 时按跟随行每个匹配变换 ROI 执行一次
        final lines = <LineResult>[];
        for (final pose in _followPoses(step)) {
          final r = pose == null ? roi : _followedRoi(roi, pose);
          final line = VisionMatcher.findLineInRoi(
            gray,
            r,
            threshold: p['threshold'] ?? 30,
          );
          if (line != null) lines.add(line);
        }
        if (lines.isEmpty) {
          step.result.error = '未找到边缘点';
          _log('找直线：未找到边缘点', error: true);
        } else {
          // dscam out_res：每产品 [rowBegin, colBegin, rowEnd, colEnd]
          step.result.lines = lines;
          step.result.outdata = [
            for (final l in lines)
              [l.rowBegin, l.colBegin, l.rowEnd, l.colEnd],
          ];
          _log('找直线：${lines.length} 条'
              '${lines.isNotEmpty ? '，第一条 ${lines.first.pointCount} 个边缘点' : ''}');
        }
      case VisionStepType.fitCircle:
        final roi = step.roi;
        if (roi == null) throw Exception('未框选圆');
        final circles = <CircleResult>[];
        for (final pose in _followPoses(step)) {
          final r = pose == null ? roi : _followedRoi(roi, pose);
          final circle = VisionMatcher.findCircleInRoi(
            gray,
            r,
            len1: p['len1'] ?? 20,
            threshold: p['threshold'] ?? 15,
            startagl: p['startagl'] ?? 0,
            extentagl: p['extentagl'] ?? 0,
          );
          if (circle != null) circles.add(circle);
        }
        if (circles.isEmpty) {
          step.result.error = '未找到边缘点';
          _log('找圆：未找到边缘点', error: true);
        } else {
          // dscam out_res：每产品 [row, col, radius]
          step.result.circles = circles;
          step.result.outdata = [
            for (final c in circles) [c.row, c.col, c.radius],
          ];
          _log('找圆：${circles.length} 个，'
              '半径 ${circles.first.radius.toStringAsFixed(1)}');
        }
      case VisionStepType.outDelta:
        // dscam OUT_DELTA：公式 → 每产品 [r,c,a] 或 [r,c,a,n]
        // → offset 随产品角度旋转补偿（像素侧）→ global_rcan
        // → rcan_to_world → 显示/发送 X= Y= A= N=
        final mres = cmdToVal(step.instr, _outdataCube(step));
        if (mres == null || mres.any((r) => !outDeltaRowValid(r))) {
          step.result.error = '输出结果：公式无效（每行须为 r,c,a 或 r,c,a,n）'
              '${step.instr.isEmpty ? '，公式为空' : '：${step.instr}'}';
          _log(step.result.error!, error: true);
          return;
        }
        final rcan = <List<double>>[];
        for (final row in mres) {
          final pn = row.length >= 4 ? row[3].round() : 0;
          final t = applyOutDeltaOffset(
            row: row[0],
            col: row[1],
            agl: row[2],
            offsetx: p['offsetx'] ?? 0,
            offsety: p['offsety'] ?? 0,
            offseta: p['offseta'] ?? 0,
          );
          rcan.add([t.row, t.col, t.agl, pn.toDouble()]);
        }
        step.result.outdata = mres;
        step.result.rcan = rcan;
        final xyan = rcanToWorld(
          rcan,
          imageWid: imgW,
          imageHei: imgH,
          camPixelMm: _model.calib.camPixelMm,
          camCalibAgl: _model.calib.camCalibAgl,
          offsetA: _model.calib.offsetA,
        );
        step.result.xyan = xyan;
        // 日志/显示格式对齐 dscam：X=%.3f Y=%.3f A=%.3f N=%d
        step.result.outputs = [
          for (final r in xyan)
            'X=${r[0].toStringAsFixed(3)} Y=${r[1].toStringAsFixed(3)} '
                'A=${r[2].toStringAsFixed(3)} N=${r[3].round()}',
        ];
        _log('输出结果：${xyan.length} 条');
    }
  }

  /// 公式引用表（cube：index=步骤序号）。当前及之后的步骤输出视为空
  /// （dscam 中 mesure_out 为上轮旧值，置空更安全、语义更明确）。
  List<List<List<double>>> _outdataCube(VisionStep current) {
    final cube = <List<List<double>>>[];
    var past = true;
    for (final s in _model.steps) {
      if (identical(s, current)) past = false;
      cube.add(past ? s.result.outdata : const []);
    }
    return cube;
  }

  /// 跟随位姿列表：follow<0 → [null]（单次执行）；否则取跟随行 outdata
  /// 每行 [row, col, angle, ...]（对齐 dscam i_res = 跟随行 out_res）。
  List<(double row, double col, double agl)?> _followPoses(VisionStep step) {
    final follow = step.params['follow']?.toInt() ?? -1;
    if (follow < 0 || follow >= _model.steps.length) return const [null];
    final poses = <(double, double, double)?>[];
    for (final row in _model.steps[follow].result.outdata) {
      if (row.length < 3) continue;
      poses.add((row[0], row[1], row[2]));
    }
    return poses.isEmpty ? const [null] : poses;
  }

  /// 按 dscam transformPoint 变换 ROI（卡尺线/圆）。
  VisionRoiShape _followedRoi(
    VisionRoiShape roi,
    (double row, double col, double agl) pose,
  ) {
    final t = transformRoiPoint(
      row: roi.p1.dy,
      col: roi.p1.dx,
      phiDeg: roi.phi,
      poseRow: pose.$1,
      poseCol: pose.$2,
      poseAglDeg: pose.$3,
    );
    final r = VisionRoiShape(
      id: roi.id,
      type: roi.type,
      p1: Offset(t.col, t.row),
      phi: t.phiDeg,
      len1: roi.len1,
      len2: roi.len2,
    );
    if (roi.type == VisionRoiType.rect) r.p2 = roi.p2;
    return r;
  }

  @override
  Widget build(BuildContext context) {
    final body = Column(
      children: [
        _buildToolbar(),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Container(
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.75),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: LpRobotColors.primary.withValues(alpha: 0.3),
                      ),
                    ),
                    child: VisionImageCanvas(
                      model: _model,
                      image: _displayImage,
                    ),
                  ),
                ),
              ),
              _buildRightPanel(),
            ],
          ),
        ),
        _buildStepBar(),
      ],
    );
    if (widget.embedded) return body;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: LpPageBackground(child: SafeArea(child: body)),
    );
  }

  // ---------------------------------------------------------------- 工具栏

  Widget _buildToolbar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
      child: Row(
        children: [
          if (!widget.embedded)
            IconButton(
              tooltip: '返回',
              onPressed: () => Navigator.of(context).maybePop(),
              icon: const Icon(Icons.arrow_back),
            ),
          FilledButton.tonalIcon(
            onPressed: _openImage,
            icon: const Icon(Icons.folder_open),
            label: const Text('打开图片'),
          ),
          const SizedBox(width: 12),
          ListenableBuilder(
            listenable: _model,
            builder: (context, _) => SegmentedButton<VisionToolMode>(
              segments: const [
                ButtonSegment(
                  value: VisionToolMode.select,
                  label: Text('选择'),
                  icon: Icon(Icons.near_me_outlined),
                ),
                ButtonSegment(
                  value: VisionToolMode.rect,
                  label: Text('模板框'),
                  icon: Icon(Icons.crop_free),
                ),
                ButtonSegment(
                  value: VisionToolMode.rect2,
                  label: Text('卡尺线'),
                  icon: Icon(Icons.straighten),
                ),
                ButtonSegment(
                  value: VisionToolMode.circle,
                  label: Text('圆'),
                  icon: Icon(Icons.radio_button_unchecked),
                ),
              ],
              selected: {_model.toolMode},
              onSelectionChanged: (s) => _model.setTool(s.first),
              showSelectedIcon: false,
              style: const ButtonStyle(
                visualDensity: VisualDensity.compact,
              ),
            ),
          ),
          const Spacer(),
          FilledButton.icon(
            onPressed: _running ? null : _runAll,
            icon: _running
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.play_arrow),
            label: const Text('执行全部'),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------- 右栏

  Widget _buildRightPanel() {
    return Container(
      width: _panelWidth,
      margin: const EdgeInsets.fromLTRB(0, 6, 8, 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: LpRobotColors.primary.withValues(alpha: 0.3)),
      ),
      child: ListenableBuilder(
        listenable: _model,
        builder: (context, _) {
          final step = _model.selectedStep;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 上部（步骤编辑 + 标定参数）整体可滚动：参数较多时不再溢出
              Expanded(
                flex: 7,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (step != null) _buildStepEditor(step),
                      if (step == null)
                        const Padding(
                          padding: EdgeInsets.all(12),
                          child: Text(
                            '左侧画布框选 ROI 自动添加步骤，\n或用底部「+」追加步骤。\n点击节点查看/编辑参数。',
                            style: TextStyle(fontSize: 13),
                          ),
                        ),
                      const Divider(height: 1),
                      _buildCalibPanel(),
                    ],
                  ),
                ),
              ),
              const Divider(height: 1),
              Expanded(flex: 3, child: _buildLogPanel()),
            ],
          );
        },
      ),
    );
  }

  Widget _buildStepEditor(VisionStep step) {
    final labels = stepParamLabels(step.type);
    final enums = stepParamEnums(step.type);
    return Padding(
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  step.type.label,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
              ),
              if (step.type.needsRoi)
                IconButton(
                  tooltip: '删除步骤',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _model.removeStep(step.id),
                  icon: const Icon(Icons.delete_outline, size: 20),
                ),
            ],
          ),
          if (step.roi != null)
            Text(_roiInfo(step.roi!), style: const TextStyle(fontSize: 12)),
          // 计算公式（CAL_ARITH / OUT_DELTA，对齐 dscam mesurePara 的 instr）
          if (step.type == VisionStepType.calArith ||
              step.type == VisionStepType.outDelta) ...[
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(
                    width: 96,
                    child: Text('计算公式', style: TextStyle(fontSize: 12)),
                  ),
                  Expanded(
                    child: TextFormField(
                      key: ValueKey('instr_${step.id}'),
                      initialValue: step.instr,
                      style: const TextStyle(fontSize: 12),
                      decoration: const InputDecoration(
                        isDense: true,
                        hintText: '如 V1.0;V1.1;V1.2;V1.3',
                      ),
                      onChanged: (v) {
                        step.instr = v;
                        _model.notifyChanged();
                      },
                    ),
                  ),
                ],
              ),
            ),
            Text(
              '公式：V行 / V行.位 引用步骤输出，函数 lgx lgw lst dis dst agl '
              'csp vtl ftl mdp mdl vpl clp trl abs max min，运算 + - * / ;',
              style: TextStyle(fontSize: 11, color: Colors.black54),
            ),
          ],
          if (labels.isNotEmpty)
            ...labels.entries.map((e) {
              // 跟随参数：下拉选前序步骤（对齐 dscam in_para[1] follow 行号）
              if (e.key == 'follow') {
                final priorSteps = <VisionStep>[];
                for (final s in _model.steps) {
                  if (identical(s, step)) break;
                  if (s.result.outdata.isNotEmpty) priorSteps.add(s);
                }
                return _followField(
                  step: step,
                  priorSteps: priorSteps,
                  fieldKey: 'p_${step.id}_${e.key}',
                );
              }
              // 枚举参数用下拉框（对齐 dscam 取值），数值参数用输入框
              if (enums[e.key] != null) {
                return _enumField(
                  label: e.value,
                  value: step.params[e.key] ?? 0,
                  options: enums[e.key]!,
                  onChanged: (v) => _model.updateParam(step, e.key, v),
                  fieldKey: 'p_${step.id}_${e.key}',
                );
              }
              return _numField(
                label: e.value,
                value: step.params[e.key] ?? 0,
                onChanged: (v) => _model.updateParam(step, e.key, v),
                fieldKey: 'p_${step.id}_${e.key}',
              );
            }),
          const SizedBox(height: 4),
          _buildStepResult(step),
        ],
      ),
    );
  }

  /// ROI 几何信息（row/col 顺序，对齐 dscam rect2ROI / 圆）。
  String _roiInfo(VisionRoiShape roi) => switch (roi.type) {
        VisionRoiType.rect =>
          'ROI：(row=${roi.p1.dy.round()},col=${roi.p1.dx.round()}) - '
              '(row=${roi.p2.dy.round()},col=${roi.p2.dx.round()})',
        VisionRoiType.rect2 =>
          '卡尺：中心(row=${roi.p1.dy.round()},col=${roi.p1.dx.round()}) '
              '角度=${roi.phi.toStringAsFixed(1)}° len1=${roi.len1.round()} '
              'len2=${roi.len2.round()}',
        VisionRoiType.circle =>
          '圆：中心(row=${roi.p1.dy.round()},col=${roi.p1.dx.round()}) '
              '半径=${roi.len1.round()}',
      };

  Widget _enumField({
    required String label,
    required double value,
    required Map<double, String> options,
    required ValueChanged<double> onChanged,
    String? fieldKey,
  }) {
    // 取值可能不在选项里（旧工程文件），兜底显示首个选项
    final double current;
    if (options.containsKey(value)) {
      current = value;
    } else {
      current = options.isEmpty ? 0 : options.keys.first;
    }
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          SizedBox(
            width: 96,
            child: Text(label, style: const TextStyle(fontSize: 12)),
          ),
          Expanded(
            child: DropdownButtonFormField<double>(
              key: fieldKey == null ? null : ValueKey(fieldKey),
              initialValue: current,
              isDense: true,
              style: const TextStyle(fontSize: 13, color: Colors.black87),
              decoration: const InputDecoration(
                isDense: true,
                border: OutlineInputBorder(),
                contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              ),
              items: [
                for (final entry in options.entries)
                  DropdownMenuItem(
                    value: entry.key,
                    child: Text(entry.value),
                  ),
              ],
              onChanged: (v) {
                if (v != null) onChanged(v);
              },
            ),
          ),
        ],
      ),
    );
  }

  /// 「跟随」下拉：-1=不跟随，否则选一个已产生结果的前序步骤
  /// （对齐 dscam in_para[1] follow：跟随其每个匹配结果执行）。
  Widget _followField({
    required VisionStep step,
    required List<VisionStep> priorSteps,
    required String fieldKey,
  }) {
    final cur = step.params['follow']?.toInt() ?? -1;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          const SizedBox(
            width: 96,
            child: Text('跟随', style: TextStyle(fontSize: 12)),
          ),
          Expanded(
            child: DropdownButton<double>(
              key: ValueKey(fieldKey),
              isExpanded: true,
              isDense: true,
              value: priorSteps.any((s) => _model.steps.indexOf(s) == cur)
                  ? cur.toDouble()
                  : -1,
              items: [
                const DropdownMenuItem(value: -1, child: Text('不跟随')),
                for (final s in priorSteps)
                  DropdownMenuItem(
                    value: _model.steps.indexOf(s).toDouble(),
                    child: Text('${_model.steps.indexOf(s)}. ${s.type.label}'),
                  ),
              ],
              onChanged: (v) {
                if (v != null) _model.updateParam(step, 'follow', v);
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStepResult(VisionStep step) {
    final r = step.result;
    if (r.error != null) {
      return Text(
        '错误：${r.error}',
        style: const TextStyle(color: Colors.red, fontSize: 12),
      );
    }
    final rows = <String>[];
    for (var i = 0; i < r.matches.length; i++) {
      final m = r.matches[i];
      rows.add('#$i row=${m.row.toStringAsFixed(1)} col=${m.col.toStringAsFixed(1)} '
          'angle=${m.angle.toStringAsFixed(1)}° score=${m.score.toStringAsFixed(3)}');
    }
    for (var i = 0; i < r.lines.length; i++) {
      final line = r.lines[i];
      rows.add('#$i rowBegin=${line.rowBegin.toStringAsFixed(1)} '
          'colBegin=${line.colBegin.toStringAsFixed(1)} '
          'rowEnd=${line.rowEnd.toStringAsFixed(1)} '
          'colEnd=${line.colEnd.toStringAsFixed(1)}');
    }
    for (var i = 0; i < r.circles.length; i++) {
      final circle = r.circles[i];
      rows.add('#$i row=${circle.row.toStringAsFixed(1)} '
          'col=${circle.col.toStringAsFixed(1)} '
          'radius=${circle.radius.toStringAsFixed(1)}');
    }
    // 公式计算 / 输出结果：显示 outdata（每产品一行，对齐 dscam out_res）
    if (r.outdata.isNotEmpty && r.matches.isEmpty && r.lines.isEmpty) {
      for (var i = 0; i < r.outdata.length; i++) {
        rows.add('#$i ${r.outdata[i].map((v) => v.toStringAsFixed(3)).join(", ")}');
      }
    }
    if (r.outputs.isNotEmpty) {
      rows.addAll(r.outputs.map((o) => '输出 $o'));
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.only(top: 4),
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(6),
      ),
      constraints: const BoxConstraints(maxHeight: 160),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: rows
              .map((t) => Text(t, style: const TextStyle(fontSize: 12)))
              .toList(),
        ),
      ),
    );
  }

  Widget _numField({
    required String label,
    required double value,
    required ValueChanged<double> onChanged,
    String? fieldKey,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          SizedBox(
            width: 96,
            child: Text(label, style: const TextStyle(fontSize: 12)),
          ),
          Expanded(
            child: TextFormField(
              // 步骤切换时必须用 key 重建字段，否则 TextFormField 复用旧 state 显示旧值
              key: fieldKey == null ? null : ValueKey(fieldKey),
              initialValue: _fmtNum(value),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
                signed: true,
              ),
              style: const TextStyle(fontSize: 13),
              decoration: const InputDecoration(
                isDense: true,
                border: OutlineInputBorder(),
                contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              ),
              onChanged: (t) {
                final v = double.tryParse(t.trim());
                if (v != null) onChanged(v);
              },
            ),
          ),
        ],
      ),
    );
  }

  static String _fmtNum(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();

  Widget _buildCalibPanel() {
    final c = _model.calib;
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        dense: true,
        title: const Text('标定参数',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
        childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
        children: [
          _numField(
            label: '毫米/像素',
            value: c.camPixelMm,
            onChanged: (v) => _model.updateCalib((c) => c.camPixelMm = v),
            fieldKey: 'calib_pixelMm',
          ),
          _numField(
            label: '标定角度(°)',
            value: c.camCalibAgl,
            onChanged: (v) => _model.updateCalib((c) => c.camCalibAgl = v),
            fieldKey: 'calib_agl',
          ),
          _numField(
            label: 'X补偿(mm)',
            value: c.offsetX,
            onChanged: (v) => _model.updateCalib((c) => c.offsetX = v),
            fieldKey: 'calib_offX',
          ),
          _numField(
            label: 'Y补偿(mm)',
            value: c.offsetY,
            onChanged: (v) => _model.updateCalib((c) => c.offsetY = v),
            fieldKey: 'calib_offY',
          ),
          _numField(
            label: 'A补偿(°)',
            value: c.offsetA,
            onChanged: (v) => _model.updateCalib((c) => c.offsetA = v),
            fieldKey: 'calib_offA',
          ),
        ],
      ),
    );
  }

  Widget _buildLogPanel() {
    return Container(
      color: Colors.black.withValues(alpha: 0.05),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 2),
            child: Text('日志',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          ),
          Expanded(
            child: SingleChildScrollView(
              controller: _logScroll,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: _logs
                    .map((t) => Text(
                          t,
                          style: const TextStyle(
                              fontSize: 12, fontFamily: 'monospace'),
                        ))
                    .toList(),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------- 步骤栏

  Widget _buildStepBar() {
    return Container(
      margin: const EdgeInsets.fromLTRB(8, 0, 8, 6),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: LpRobotColors.primary.withValues(alpha: 0.3)),
      ),
      child: ListenableBuilder(
        listenable: _model,
        builder: (context, _) => Row(
          children: [
            PopupMenuButton<VisionStepType>(
              tooltip: '追加步骤',
              onSelected: (t) => _addStepByType(t),
              itemBuilder: (ctx) => [
                for (final t in VisionStepType.values)
                  if (t != VisionStepType.getImage)
                    PopupMenuItem(value: t, child: Text(t.label)),
              ],
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                decoration: BoxDecoration(
                  color: LpRobotColors.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.add, size: 18),
                    Text(' 添加步骤', style: TextStyle(fontSize: 13)),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (var i = 0; i < _model.steps.length; i++) ...[
                      if (i > 0)
                        const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 2),
                          child: Icon(Icons.arrow_forward_ios,
                              size: 12, color: Colors.black45),
                        ),
                      _stepNode(_model.steps[i], i),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _addStepByType(VisionStepType t) {
    if (!_model.hasImageStep && t != VisionStepType.getImage) {
      _model.ensureImageStep();
    }
    if (t.needsRoi && _displayImage != null) {
      // 默认 ROI 放在图像中心，用户可在画布拖拽调整
      final iw = _displayImage!.width.toDouble();
      final ih = _displayImage!.height.toDouble();
      final roi = switch (t) {
        VisionStepType.shapeModel => VisionRoiShape(
            id: 'roi_${DateTime.now().microsecondsSinceEpoch}',
            type: VisionRoiType.rect,
            p1: Offset(iw * 0.4, ih * 0.4),
            p2: Offset(iw * 0.6, ih * 0.6),
          ),
        VisionStepType.fitLine => VisionRoiShape(
            id: 'roi_${DateTime.now().microsecondsSinceEpoch}',
            type: VisionRoiType.rect2,
            p1: Offset(iw * 0.5, ih * 0.5),
            phi: 0,
            len1: iw * 0.2,
            len2: 15,
          ),
        VisionStepType.fitCircle => VisionRoiShape(
            id: 'roi_${DateTime.now().microsecondsSinceEpoch}',
            type: VisionRoiType.circle,
            p1: Offset(iw * 0.5, ih * 0.5),
            len1: math.min(iw, ih) * 0.2,
          ),
        _ => null,
      };
      _model.addStep(t, roi: roi);
    } else {
      _model.addStep(t);
    }
  }

  Widget _stepNode(VisionStep step, int index) {
    final selected = step.id == _model.selectedStepId;
    final hasErr = step.result.error != null;
    final color = hasErr
        ? Colors.red
        : (selected ? LpRobotColors.primary : Colors.black54);
    final icon = switch (step.type) {
      VisionStepType.getImage => Icons.image_outlined,
      VisionStepType.calArith => Icons.functions,
      VisionStepType.shapeModel => Icons.crop_free,
      VisionStepType.fitLine => Icons.straighten,
      VisionStepType.fitCircle => Icons.radio_button_unchecked,
      VisionStepType.outDelta => Icons.output,
    };
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => _model.select(step.id),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: selected
              ? LpRobotColors.primary.withValues(alpha: 0.16)
              : Colors.black.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color, width: selected ? 1.5 : 1),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: color),
            const SizedBox(width: 4),
            Text(
              '${index == 0 ? '' : '$index.'}${step.type.label}',
              style: TextStyle(fontSize: 12, color: color),
            ),
            if (step.type != VisionStepType.getImage) ...[
              const SizedBox(width: 4),
              InkWell(
                onTap: () => _model.removeStep(step.id),
                child: Icon(Icons.close, size: 13, color: Colors.red.shade300),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
