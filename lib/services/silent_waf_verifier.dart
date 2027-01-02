import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:in_app_webview_flutter/flutter_inappwebview.dart';

import '../core/app_config.dart';
import 'waf_verification_helper.dart';

/// 后台静默完成阿里云 ESA 滑块验证的单例入口。
///
/// 通过挂载在 [MaterialApp.builder] 里的 [SilentWafVerifierLayer] 工作。
class SilentWafVerifier {
  SilentWafVerifier._();

  static final SilentWafVerifier instance = SilentWafVerifier._();

  Future<bool> Function()? _runner;

  void registerRunner(Future<bool> Function()? runner) {
    _runner = runner;
  }

  /// 尝试在后台（不弹任何可见页面）完成验证。
  ///
  /// 成功返回 true；风控坚持要求人工滑动或非 Android 平台时返回 false，
  /// 调用方再决定是否弹出人工验证页兜底。
  Future<bool> attempt() async {
    if (!Platform.isAndroid) return false;
    final runner = _runner;
    if (runner == null) return false;
    try {
      return await runner();
    } catch (_) {
      return false;
    }
  }
}

/// 离屏静默验证层：平时不占任何资源，验证时在页面内容下方挂载一个不可见的 WebView，
/// 自动尝试原生手势拖动滑块，结束后立即卸载 WebView。
class SilentWafVerifierLayer extends StatefulWidget {
  const SilentWafVerifierLayer({super.key});

  @override
  State<SilentWafVerifierLayer> createState() => _SilentWafVerifierLayerState();
}

class _SilentWafVerifierLayerState extends State<SilentWafVerifierLayer> {
  final Random _random = Random();

  bool _active = false;
  bool _cookiesSynced = false;
  bool _busy = false;
  int _runCounter = 0;

  InAppWebViewController? _controller;
  String _token = '';
  String _entryUrl = '';
  String get _marker => 'mt_silent=$_token';

  @override
  void initState() {
    super.initState();
    SilentWafVerifier.instance.registerRunner(_attempt);
  }

  @override
  void dispose() {
    if (SilentWafVerifier.instance._runner == _attempt) {
      SilentWafVerifier.instance.registerRunner(null);
    }
    super.dispose();
  }

  Future<bool> _attempt() async {
    if (_busy) return false;
    _busy = true;
    final int runId = ++_runCounter;

    bool finish(bool ok) {
      if (mounted && runId == _runCounter) {
        setState(() {
          _active = false;
          _cookiesSynced = false;
          _controller = null;
        });
      }
      _busy = false;
      return ok;
    }

    try {
      _token = '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
          '${_random.nextInt(1 << 20).toRadixString(36)}';
      _entryUrl = buildVerificationUrl(
        '${AppConfig.base}forum.php?mobile=2',
        'mt_silent',
        _token,
      );
      _controller = null;
      setState(() {
        _active = true;
        _cookiesSynced = false;
      });

      await syncSessionCookiesToWebView();
      if (!mounted || runId != _runCounter) {
        return finish(false);
      }
      setState(() => _cookiesSynced = true);

      final deadline = DateTime.now().add(const Duration(seconds: 28));
      var dragCount = 0;
      var cleanObservations = 0;

      while (DateTime.now().isBefore(deadline)) {
        if (!mounted || runId != _runCounter) {
          return finish(false);
        }
        await Future<void>.delayed(const Duration(milliseconds: 650));
        if (!mounted || runId != _runCounter) {
          return finish(false);
        }

        final controller = _controller;
        if (controller == null) continue;

        WafSliderGeometry? state;
        try {
          final raw = await controller.evaluateJavascript(source: kWafPageStateJs);
          state = parseWafPageState(raw, readyStateOk: true);
        } catch (_) {
          continue;
        }
        if (state == null) continue;

        if (!state.isCaptcha) {
          cleanObservations++;
          // 连续两次（间隔约 1.3 秒）都不是验证页，说明已放行并跳回正文页。
          if (cleanObservations >= 2) {
            await harvestWebViewCookiesToSession();
            if (!mounted || runId != _runCounter) return finish(false);
            return finish(true);
          }
          continue;
        }
        cleanObservations = 0;

        if (state.sliderReady && dragCount < 4) {
          dragCount++;
          await tryAutoDragOnce(controller, _marker);
          // 给服务端校验 + location.replace 跳转留出时间，再回来检查。
          await Future<void>.delayed(const Duration(milliseconds: 3000));
        }
      }

      // 超时前最后再收一次 Cookie，避免最后一次拖动刚通过就被放弃。
      await harvestWebViewCookiesToSession();
      return finish(false);
    } catch (_) {
      return finish(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_active) return const SizedBox.shrink();
    // 放在整个 App 页面下层（Scaffold 是不透明的），再加一层极低透明度与
    // IgnorePointer：既保持 Android Hybrid Composition 下 WebView 正常可见、
    // 正常排版与计时，又完全不影响用户界面与操作。
    return Positioned(
      left: 0,
      bottom: 0,
      width: 390,
      height: 740,
      child: IgnorePointer(
        child: Opacity(
          opacity: 0.02,
          child: !_cookiesSynced
              ? const SizedBox.expand()
              : InAppWebView(
                  initialUrlRequest: URLRequest(url: WebUri(_entryUrl)),
                  initialSettings: InAppWebViewSettings(
                    javaScriptEnabled: true,
                    domStorageEnabled: true,
                    thirdPartyCookiesEnabled: true,
                    supportMultipleWindows: false,
                    useHybridComposition: true,
                    userAgent: AppConfig.userAgent,
                  ),
                  onWebViewCreated: (controller) {
                    _controller = controller;
                  },
                ),
        ),
      ),
    );
  }
}
