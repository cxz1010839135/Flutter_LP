import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/lp_robot_colors.dart';
import '../../app/lp_ui_scale.dart';
import '../../app/widgets/lp_app_navigator.dart';
import '../../app/widgets/lp_page_background.dart';
import '../../app/widgets/lp_shell_edge.dart';
import '../../app/widgets/lp_robot_foot_bar.dart';
import '../../app/widgets/lp_robot_pose_bar.dart';
import '../../app/widgets/lp_robot_run_sidebar.dart';
import '../../app/widgets/lp_status_panel.dart';
import '../../blockly/blockly_demo_page.dart';
import '../../core/app_logger.dart';
import '../../core/lp_status_log.dart';
import '../../core/robot_connection_monitor.dart';
import '../../core/robot_state.dart';
import '../../core/robot_state_poller.dart';
import '../../core/robot_telemetry.dart';
import '../connect/connect_page.dart';
import '../control/control_page.dart';
import '../monitor/monitor_page.dart';
import '../vision/vision_process_page.dart';
import '../../core/robot_path_layout.dart';
import '../config_file/config_file_page.dart';
import 'home_assets.dart';
import 'home_robot_assets.dart';
import 'widgets/home_side_icon_rail.dart';

/// 视觉验证页临时入口开关：验证阶段置 true（主页中央视口右下角小按钮），
/// 验证完成后置 false 或整段移除。
const bool kVisionDebugEntry = true;

/// 主界面布局（侧栏按标注重排）。
///
/// 侧栏：顶 6.85% / 键距 5.19% / 底 18.1%；键宽随高度按切图比；
/// 水平：左右约各 7%，中间约 86%（对应键心距约 91.7%）。
class MainHomePage extends StatefulWidget {
  const MainHomePage({super.key});

  @override
  State<MainHomePage> createState() => _MainHomePageState();
}

class _MainHomePageState extends State<MainHomePage> {
  /// 单侧约 7%，中间约 86%。
  // 侧栏略加宽，配合键面 sizeScale≈1.35，避免被宽度卡住。
  static const _sideFlex = 95;
  static const _centerFlex = 810;

  static const _viewportFlex = 80;
  static const _footFlex = 20;

  @override
  void initState() {
    super.initState();
    if (RobotState.instance.isConnected) {
      RobotStatePoller.instance.start();
    }
  }

  void _openControl() {
    AppLogger.instance.logOperation('主页：打开操控页');
    Navigator.of(
      context,
    ).push<void>(MaterialPageRoute(builder: (_) => const ControlPage()));
  }

  void _openMonitor() {
    AppLogger.instance.logOperation('主页：打开监控页');
    Navigator.of(
      context,
    ).push<void>(MaterialPageRoute(builder: (_) => const MonitorPage()));
  }

  void _openTool() {
    AppLogger.instance.logOperation('主页：打开维护页');
    Navigator.of(
      context,
    ).push<void>(MaterialPageRoute(builder: (_) => const ConfigFilePage()));
  }

  Future<void> _openBlockly() async {
    // 自动运行中进入编程：对齐 Android 提示，确认后再进。
    if (RobotTelemetry.instance.isRobotMoving) {
      final go = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          title: const Text('提示信息'),
          content: const Text('请在离线模式编程保存好后再在线进入更换函数，谨慎在线直接修改可能会闪退，是否进入'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('否'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: FilledButton.styleFrom(
                backgroundColor: LpRobotColors.primary,
              ),
              child: const Text('是'),
            ),
          ],
        ),
      );
      if (go != true || !mounted) return;
    }

    AppLogger.instance.logOperation('主页：打开编程页');
    final message = await Navigator.of(context).push<String>(
      MaterialPageRoute<String>(
        // 与 v1.8.9 一致的编程页；route name 供跳过 UniformAppViewport。
        settings: const RouteSettings(name: lpBlocklyRouteName),
        builder: (_) => const BlocklyDemoPage(),
      ),
    );
    if (message != null && message.isNotEmpty && mounted) {
      LpStatusLog.instance.success(message);
      AppLogger.instance.logOperation('编程页返回: $message');
    }
  }

  void _openVisionDebug() {
    AppLogger.instance.logOperation('主页：打开视觉验证页（临时入口）');
    Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => const VisionProcessPage()),
    );
  }

  void _disconnect() {
    AppLogger.instance.logOperation('主页：断开连接并返回登录页');
    RobotConnectionMonitor.instance.resetAllRuntimeState();
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute<void>(builder: (_) => const ConnectPage()),
      (_) => false,
    );
  }

  void _backToConnect() {
    AppLogger.instance.logOperation('主页：返回登录页');
    RobotConnectionMonitor.instance.resetAllRuntimeState();
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute<void>(builder: (_) => const ConnectPage()),
      (_) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        RobotState.instance,
        RobotTelemetry.instance,
      ]),
      builder: (context, _) {
        final online = RobotState.instance.isConnected;
        final moving = RobotTelemetry.instance.isRobotMoving;

        return Scaffold(
          backgroundColor: Colors.transparent,
          body: LpPageBackground(
            child: Column(
              children: [
                LpRobotPoseBar(
                  showConnectionActions: true,
                  onDisconnect: online ? _disconnect : null,
                  onBackToConnect: online ? null : _backToConnect,
                ),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      // 标注左边距约 0.78%。
                      final edgePad = math.max(
                        2.0,
                        constraints.maxWidth * 0.0078,
                      );
                      final padY = math.max(2.0, constraints.maxHeight * 0.008);
                      return LpShellContentFrame(
                        padding: EdgeInsets.fromLTRB(
                          edgePad,
                          padY,
                          edgePad,
                          padY,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              flex: _sideFlex,
                              child: _MainNavRail(
                                onControl: moving ? null : _openControl,
                                onProgram: _openBlockly,
                                // 离线预览：监控/维护页离线也可进入浏览（页面自身有空态兜底）。
                                onMonitor: _openMonitor,
                                onTool: _openTool,
                              ),
                            ),
                            Expanded(
                              flex: _centerFlex,
                              child: Padding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: edgePad,
                                ),
                                child: Column(
                                  children: [
                                    Expanded(
                                      flex: _viewportFlex,
                                      child: kVisionDebugEntry
                                          ? Stack(
                                              children: [
                                                _RobotViewport(online: online),
                                                Positioned(
                                                  right: 8,
                                                  bottom: 8,
                                                  child: FilledButton.tonalIcon(
                                                    onPressed:
                                                        _openVisionDebug,
                                                    icon: const Icon(
                                                        Icons.visibility, size: 16),
                                                    label: const Text('视觉验证',
                                                        style: TextStyle(
                                                            fontSize: 12)),
                                                    style:
                                                        FilledButton.styleFrom(
                                                      visualDensity:
                                                          VisualDensity.compact,
                                                      backgroundColor:
                                                          Colors.white
                                                              .withValues(
                                                                  alpha: 0.85),
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            )
                                          : _RobotViewport(online: online),
                                    ),
                                    Expanded(
                                      flex: _footFlex,
                                      child: const LpRobotFootBar(
                                        canvasColor: Colors.transparent,
                                        ioSurfaceColor: Colors.transparent,
                                        compactStatus: true,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            Expanded(
                              flex: _sideFlex,
                              child: const LpRobotRunSidebar(),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
                const LpStatusPanel(),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 左侧四键：操控 / 编程 / 监控 / 维护。
class _MainNavRail extends StatelessWidget {
  const _MainNavRail({
    required this.onControl,
    required this.onProgram,
    required this.onMonitor,
    required this.onTool,
  });

  final VoidCallback? onControl;
  final VoidCallback onProgram;
  final VoidCallback? onMonitor;
  final VoidCallback? onTool;

  @override
  Widget build(BuildContext context) {
    return HomeSideIconRail(
      items: [
        HomeSideIconItem(
          configOffName: RobotPathLayout.mainNavControlOff,
          configOnName: RobotPathLayout.mainNavControlOn,
          assetOff: HomeAssets.mainNavControlOff,
          assetOn: HomeAssets.mainNavControlOn,
          label: '操控',
          onTap: onControl,
        ),
        HomeSideIconItem(
          configOffName: RobotPathLayout.mainNavProgramOff,
          configOnName: RobotPathLayout.mainNavProgramOn,
          assetOff: HomeAssets.mainNavProgramOff,
          assetOn: HomeAssets.mainNavProgramOn,
          label: '编程',
          onTap: onProgram,
        ),
        HomeSideIconItem(
          configOffName: RobotPathLayout.mainNavMonitorOff,
          configOnName: RobotPathLayout.mainNavMonitorOn,
          assetOff: HomeAssets.mainNavMonitorOff,
          assetOn: HomeAssets.mainNavMonitorOn,
          label: '监控',
          onTap: onMonitor,
        ),
        HomeSideIconItem(
          configOffName: RobotPathLayout.mainNavToolOff,
          configOnName: RobotPathLayout.mainNavToolOn,
          assetOff: HomeAssets.mainNavToolOff,
          assetOn: HomeAssets.mainNavToolOn,
          label: '维护',
          onTap: onTool,
        ),
      ],
    );
  }
}

/// 中央视口：机台在视口内居中（机型名改在底栏左侧，避免重复）。
class _RobotViewport extends StatelessWidget {
  const _RobotViewport({required this.online});

  final bool online;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        RobotState.instance,
        RobotTelemetry.instance,
      ]),
      builder: (context, _) {
        final t = RobotTelemetry.instance;
        final moving = t.isRobotMoving;
        final asset = HomeRobotAssets.diagramForRobotType(
          RobotState.instance.robotType,
        );

        return LayoutBuilder(
          builder: (context, constraints) {
            final availW = constraints.maxWidth;
            final availH = constraints.maxHeight;
            final movingSize = LpUiScale.scaledForConstraints(constraints, 13);

            // 机台略放大（相对原框约 85%，此前 70% 偏小）。
            final imageW = availW * 0.58 * 0.85;
            final imageH = availH * 0.86 * 0.85;

            return Stack(
              fit: StackFit.expand,
              children: [
                Positioned(
                  left: (availW - imageW) / 2,
                  top: (availH - imageH) / 2,
                  width: imageW,
                  height: imageH,
                  child: Image.asset(
                    asset,
                    fit: BoxFit.contain,
                    alignment: Alignment.center,
                    filterQuality: FilterQuality.medium,
                    errorBuilder: (context, error, stackTrace) {
                      return Center(
                        child: Icon(
                          Icons.precision_manufacturing_outlined,
                          size: math.min(imageW, imageH) * 0.4,
                          color: LpRobotColors.textDark.withValues(alpha: 0.75),
                        ),
                      );
                    },
                  ),
                ),
                if (online && moving)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: availH * 0.02,
                    child: Text(
                      '自动运行中',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: movingSize,
                        color: LpRobotColors.liveValue,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }
}
