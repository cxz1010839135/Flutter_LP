import 'package:flutter/material.dart';

import '../../app/lp_robot_colors.dart';
import '../../core/app_logger.dart';
import '../../core/robot_state.dart';
import '../../core/robot_state_poller.dart';
import '../config_file/config_file_page.dart';
import '../vision/vision_process_page.dart';

/// 视觉机型首页（控制器上报型号以 SJ 开头时进入）。
///
/// 按用户要求：进入后只显示视觉流程处理页这一个界面，
/// 右下角单独保留一个「维护」入口（进 [ConfigFilePage]）。
/// 流程页左上角返回键回到连接页（连接页保留在路由栈底）。
class VisionHomePage extends StatefulWidget {
  const VisionHomePage({super.key});

  @override
  State<VisionHomePage> createState() => _VisionHomePageState();
}

class _VisionHomePageState extends State<VisionHomePage> {
  @override
  void initState() {
    super.initState();
    if (RobotState.instance.isConnected) {
      RobotStatePoller.instance.start();
    }
  }

  void _openTool() {
    AppLogger.instance.logOperation('视觉主页：打开维护页');
    Navigator.of(
      context,
    ).push<void>(MaterialPageRoute(builder: (_) => const ConfigFilePage()));
  }

  @override
  Widget build(BuildContext context) {
    // 视觉流程处理页（embedded=false）自带页面背景与左上角返回键。
    return Stack(
      children: [
        const Positioned.fill(child: VisionProcessPage()),
        Positioned(
          right: 12,
          bottom: 12,
          child: _MaintenanceEntry(onTap: _openTool),
        ),
      ],
    );
  }
}

/// 右下角「维护」入口：白底圆角小卡，橙色扳手图标 + 文字（对齐维护切图）。
class _MaintenanceEntry extends StatefulWidget {
  const _MaintenanceEntry({required this.onTap});

  final VoidCallback onTap;

  @override
  State<_MaintenanceEntry> createState() => _MaintenanceEntryState();
}

class _MaintenanceEntryState extends State<_MaintenanceEntry> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final accent = LpRobotColors.primary;
    return Tooltip(
      message: '维护',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: accent.withValues(alpha: _hovered ? 0.85 : 0.35),
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: _hovered ? 0.14 : 0.08),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.build, size: 26, color: accent),
                const SizedBox(height: 2),
                Text(
                  '维护',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: accent,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
