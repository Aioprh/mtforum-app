import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:in_app_webview_flutter/flutter_inappwebview.dart';

import '../../core/app_config.dart';
import '../../services/waf_verification_helper.dart';

/// 站点启用阿里云 ESA 滑块验证时的应用内验证页。
///
/// 静默自动验证未能通过时才会进入本页。进入后仍会用原生触摸事件自动尝试
/// 拖几次滑块，自动通过直接返回；风控坚持要真人操作时用户可手动拖动。
class SecurityVerificationPage extends StatefulWidget {
  const SecurityVerificationPage({super.key, this.entryUrl});

  /// 验证入口地址；默认打开站点首页，避免直接落在附件下载等有副作用的地址。
  final String? entryUrl;

  @override
  State<SecurityVerificationPage> createState() => _SecurityVerificationPageState();
}

class _SecurityVerificationPageState extends State<SecurityVerificationPage> {
  late final String _token;
  late final String _entry;
  late final bool _canAutoDrag;

  InAppWebViewController? _controller;
  bool _cookiesSynced = false;
  bool _finished = false;
  bool _loading = true;
  bool _autoDragging = false;
  String _hint = '正在准备验证…';

  String get _marker => 'mt_verify=$_token';

  @override
  void initState() {
    super.initState();
    _token = '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
        '${Random().nextInt(1 << 20).toRadixString(36)}';
    final rawBase = widget.entryUrl ?? '${AppConfig.base}forum.php?mobile=2';
    final hasMarker = !rawBase.contains('mod=attachment');
    // 附件直链不加标记参数，避免跳转回直链时触发 WebView 内下载。
    _entry = hasMarker ? buildVerificationUrl(rawBase, 'mt_verify', _token) : rawBase;
    _canAutoDrag = Platform.isAndroid && hasMarker;
    unawaited(_prepare());
  }

  Future<void> _prepare() async {
    try {
      await syncSessionCookiesToWebView().timeout(const Duration(seconds: 3));
    } catch (_) {
      // 同步超时或失败也继续加载验证页，避免一直转圈。
    }
    if (mounted) setState(() => _cookiesSynced = true);
  }

  Future<void> _finish(bool passed) async {
    if (_finished) return;
    _finished = true;
    try {
      await harvestWebViewCookiesToSession().timeout(const Duration(seconds: 3));
    } catch (_) {
      // 收 Cookie 失败或超时也照常关闭验证页，原请求会按现有 Cookie 重试。
    }
    if (mounted) Navigator.of(context).pop(passed);
  }

  Future<void> _runAutoDragAttempts() async {
    if (_autoDragging || !_canAutoDrag) return;
    _autoDragging = true;
    var attempts = 0;
    final deadline = DateTime.now().add(const Duration(seconds: 18));
    try {
      while (mounted &&
          !_finished &&
          attempts < 4 &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 1600));
        if (!mounted || _finished) return;
        final controller = _controller;
        if (controller == null) {
          attempts++;
          continue;
        }
        WafSliderGeometry? state;
        try {
          final raw = await controller
              .evaluateJavascript(source: kWafPageStateJs)
              .timeout(const Duration(seconds: 2));
          state = parseWafPageState(raw, readyStateOk: true);
        } catch (_) {
          attempts++;
          continue;
        }
        if (state == null) {
          attempts++;
          continue;
        }
        if (!state.isCaptcha) {
          await _finish(true);
          return;
        }
        if (!state.sliderReady) {
          attempts++;
          continue;
        }
        attempts++;
        if (mounted) {
          setState(() => _hint = attempts == 1
              ? '正在尝试自动滑动验证，也可以直接手动拖动…'
              : '正在自动重试第 $attempts 次滑动…');
        }
        await tryAutoDragOnce(controller, _marker);
        await Future<void>.delayed(const Duration(milliseconds: 2400));
      }
    } finally {
      _autoDragging = false;
      if (mounted && !_finished) {
        setState(() => _hint = '如未自动通过，请手动按住滑块拖动到最右边');
      }
    }
  }

  Future<void> _onLoadStop(InAppWebViewController controller, WebUri? url) async {
    if (_finished) return;
    final uri = Uri.tryParse(url?.toString() ?? '');
    if (uri == null || !AppConfig.isForumHost(uri.host)) return;
    var stillCaptcha = false;
    try {
      final result = await controller
          .evaluateJavascript(
            source: "!!document.getElementById('renderData') || !!document.querySelector('#aliyunCaptcha-sliding-slider') || document.title === '滑动验证页面'",
          )
          .timeout(const Duration(seconds: 2));
      stillCaptcha = result == true || '$result' == 'true';
    } catch (_) {
      // 页面里没有可执行环境时按验证完成处理，交给后面的 Cookie 判断。
    }
    if (stillCaptcha) {
      if (mounted) {
        setState(() => _hint = _canAutoDrag
            ? '正在尝试自动滑动验证，也可以直接手动拖动…'
            : '请按住滑块拖动到最右边完成验证');
      }
      unawaited(_runAutoDragAttempts());
      return;
    }
    await _finish(true);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('安全验证'),
        actions: [
          IconButton(
            tooltip: '刷新验证页',
            onPressed: () {
              setState(() => _hint = '正在重新加载验证…');
              _controller?.reload();
              unawaited(_runAutoDragAttempts());
            },
            icon: const Icon(Icons.refresh_rounded),
          ),
          TextButton(
            onPressed: () => _finish(true),
            child: const Text('已完成'),
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            color: scheme.surfaceContainerHighest,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                Icon(Icons.verified_user_outlined, size: 20, color: scheme.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _hint,
                    style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
                  ),
                ),
              ],
            ),
          ),
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: !_cookiesSynced
                ? const Center(child: CircularProgressIndicator())
                : InAppWebView(
                    initialUrlRequest: URLRequest(url: WebUri(_entry)),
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
                    onLoadStart: (controller, url) {
                      if (mounted) setState(() => _loading = true);
                    },
                    onLoadStop: (controller, url) async {
                      if (mounted) setState(() => _loading = false);
                      await _onLoadStop(controller, url);
                    },
                    onReceivedError: (controller, request, error) {
                      if (!mounted) return;
                      setState(() {
                        _loading = false;
                        _hint = '验证页加载失败，请检查网络后点右上角刷新';
                      });
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
