import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:webview_win_floating/webview_win_floating.dart';

import '../core/robot_path_layout.dart';

/// WebView2 用户数据目录（可写；安装到 Program Files 时必需）。
Future<String?> resolveBlocklyWebViewUserDataFolder() async {
  if (!Platform.isWindows) return null;

  final localAppData = Platform.environment['LOCALAPPDATA'];
  final root = p.normalize(
    p.join(
      localAppData ?? '',
      RobotPathLayout.windowsWritableDataParent,
      RobotPathLayout.windowsWritableDataLeaf,
      RobotPathLayout.webView2UserDataDir,
    ),
  );
  await Directory(root).create(recursive: true);
  return root;
}

/// 创建 Blockly 用 WebViewController（Android 使用 Virtual Display，避免缩到左上角）。
Future<WebViewController> createBlocklyWebViewController() async {
  late final PlatformWebViewControllerCreationParams params;
  if (WebViewPlatform.instance is AndroidWebViewPlatform) {
    params = AndroidWebViewControllerCreationParams();
  } else if (Platform.isWindows || Platform.isLinux) {
    final userDataFolder = await resolveBlocklyWebViewUserDataFolder();
    params = WindowsWebViewControllerCreationParams(
      userDataFolder: userDataFolder,
      // 加载遮罩期间会 deactivate 子树；suspend 可能导致 WebView2 初始化挂起。
      suspendDuringDeactive: false,
    );
  } else {
    params = const PlatformWebViewControllerCreationParams();
  }

  final controller = WebViewController.fromPlatformCreationParams(params);

  if (controller.platform is AndroidWebViewController) {
    final android = controller.platform as AndroidWebViewController;
    AndroidWebViewController.enableDebugging(kDebugMode);
    // 模拟器/系统字体缩放会把页面放大成「只剩一颗顶栏图标」。
    await android.enableZoom(false);
    await android.setUseWideViewPort(true);
    await android.setTextZoom(100);
  }

  return controller;
}

/// Android / Windows / Linux：页面就绪后触发 Blockly 重新计算布局。
Future<void> notifyBlocklyWebViewResized(WebViewController controller) async {
  try {
    await controller.runJavaScript('''
(function() {
  try {
    var meta = document.querySelector('meta[name=viewport]');
    if (meta) {
      meta.setAttribute('content',
        'width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no');
    }
    if (window.Code && typeof Code.resetBlocklyDragState_ === 'function') {
      Code.resetBlocklyDragState_();
    }
    if (window.Code && typeof Code.scheduleWorkspaceRerenderAfterLoad_ === 'function') {
      Code.scheduleWorkspaceRerenderAfterLoad_();
    } else if (window.Code && typeof Code.scheduleLayoutRefresh_ === 'function') {
      Code.scheduleLayoutRefresh_();
    } else {
      window.dispatchEvent(new Event('resize'));
      if (window.Blockly && Blockly.svgResize && Blockly.getMainWorkspace) {
        Blockly.svgResize(Blockly.getMainWorkspace());
      }
    }
  } catch (e) {
    console.warn('notifyBlocklyWebViewResized', e);
  }
})();
''');
  } catch (e, st) {
    debugPrint('notifyBlocklyWebViewResized failed: $e\n$st');
  }
}

/// AI 侧栏开合后：模拟折叠/展开，强制 Blockly 重算块连接与拖拽坐标。
Future<void> notifyBlocklyWorkspaceRelayout(
  WebViewController controller,
) async {
  try {
    await controller.runJavaScript('''
(function() {
  try {
    if (window.Code && typeof Code.recomputeWorkspaceBlockLayout_ === 'function') {
      Code.recomputeWorkspaceBlockLayout_();
    } else if (window.Code && typeof Code.scheduleLayoutRefresh_ === 'function') {
      Code.scheduleLayoutRefresh_();
    }
  } catch (e) {
    console.warn('notifyBlocklyWorkspaceRelayout', e);
  }
})();
''');
  } catch (e, st) {
    debugPrint('notifyBlocklyWorkspaceRelayout failed: $e\n$st');
  }
}

/// 离开编程页前销毁原生 WebView，避免 Windows 浮层残留到主页。
Future<void> teardownBlocklyWebView(WebViewController? controller) async {
  if (controller == null) return;

  try {
    await setBlocklyWebViewVisible(controller, false);

    if (Platform.isWindows || Platform.isLinux) {
      final platform = controller.platform;
      if (platform is WindowsPlatformWebViewController) {
        await platform.controller.dispose();
        await Future<void>.delayed(const Duration(milliseconds: 100));
        return;
      }
    }

    await controller.loadRequest(Uri.parse('about:blank'));
    await setBlocklyWebViewVisible(controller, false);
  } catch (e, st) {
    debugPrint('teardownBlocklyWebView failed: $e\n$st');
  }
}

/// Windows/Linux 下 [WebViewWidget] 为原生浮层，Flutter Stack 遮罩盖不住。
/// 加载/保存进度期间需调用 [setBlocklyWebViewVisible] 隐藏原生 WebView。
Future<void> setBlocklyWebViewVisible(
  WebViewController controller,
  bool visible,
) async {
  if (!Platform.isWindows && !Platform.isLinux) return;

  try {
    final platform = controller.platform;
    if (platform is WindowsPlatformWebViewController) {
      await platform.controller.setVisibility(visible);
    }
  } catch (e, st) {
    debugPrint('setBlocklyWebViewVisible failed: $e\n$st');
  }
}

/// 在 Blockly 页弹出对话框前隐藏原生 WebView，关闭后恢复显示。
Future<T?> showBlocklyAwareDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  WebViewController? webViewController,
  bool barrierDismissible = true,
}) async {
  if (webViewController != null) {
    await setBlocklyWebViewVisible(webViewController, false);
    if (Platform.isWindows || Platform.isLinux) {
      // 原生浮层隐藏需一帧以上才真正生效，避免对话框被 WebView 盖在后面。
      await Future<void>.delayed(const Duration(milliseconds: 120));
    }
  }

  if (!context.mounted) {
    if (webViewController != null) {
      await setBlocklyWebViewVisible(webViewController, true);
    }
    return null;
  }

  try {
    return await showDialog<T>(
      context: context,
      barrierDismissible: barrierDismissible,
      builder: builder,
    );
  } finally {
    if (webViewController != null) {
      await setBlocklyWebViewVisible(webViewController, true);
    }
  }
}

/// 挂载 [WebViewWidget] 后 WinWebView 会 _resume() 重新显示，需在每帧同步 visible。
class LpBlocklyWebViewHost extends StatefulWidget {
  const LpBlocklyWebViewHost({
    super.key,
    required this.controller,
    required this.visible,
  });

  final WebViewController controller;
  final bool visible;

  @override
  State<LpBlocklyWebViewHost> createState() => _LpBlocklyWebViewHostState();
}

class _LpBlocklyWebViewHostState extends State<LpBlocklyWebViewHost> {
  @override
  void initState() {
    super.initState();
    _applyVisibility();
  }

  @override
  void didUpdateWidget(LpBlocklyWebViewHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visible != widget.visible) {
      _applyVisibility();
      if (widget.visible && Platform.isAndroid) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          notifyBlocklyWebViewResized(widget.controller);
        });
      }
      if (widget.visible && (Platform.isWindows || Platform.isLinux)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          Future<void>.delayed(const Duration(milliseconds: 120), () {
            if (mounted && widget.visible) {
              notifyBlocklyWebViewResized(widget.controller);
            }
          });
        });
      }
    }
  }

  @override
  void dispose() {
    if (Platform.isWindows || Platform.isLinux) {
      unawaited(setBlocklyWebViewVisible(widget.controller, false));
    }
    super.dispose();
  }

  void _applyVisibility() {
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await setBlocklyWebViewVisible(widget.controller, widget.visible);
      if (!widget.visible && mounted) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        if (mounted) {
          await setBlocklyWebViewVisible(widget.controller, false);
        }
      }
    });
  }

  Widget _buildWebViewWidget() {
    if (Platform.isAndroid) {
      final platform = widget.controller.platform;
      if (platform is AndroidWebViewController) {
        return WebViewWidget.fromPlatformCreationParams(
          params: AndroidWebViewWidgetCreationParams(
            controller: platform,
            // 逍遥等模拟器 Virtual Display 会把 Flutter 切图纹理撑满 WebView；
            // Hybrid Composition 虽曾有缩角风险，但配合不透明遮罩 + 显隐重建更稳。
            displayWithHybridComposition: true,
            gestureRecognizers: {
              Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new),
            },
          ),
        );
      }
    }
    return WebViewWidget(controller: widget.controller);
  }

  @override
  Widget build(BuildContext context) {
    final webView = ExcludeSemantics(
      child: SizedBox.expand(child: _buildWebViewWidget()),
    );

    if (Platform.isAndroid) {
      // Hybrid Composition + 不透明遮罩（不用 Opacity）：
      // 逍遥模拟器 Virtual Display 会把顶栏刷新切图纹理撑满画布。
      return Stack(
        fit: StackFit.expand,
        children: [
          webView,
          if (!widget.visible) const ColoredBox(color: Color(0xFFF5F5F5)),
        ],
      );
    }

    return webView;
  }
}
