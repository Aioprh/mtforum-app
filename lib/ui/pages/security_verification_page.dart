import 'dart:async';

import 'package:flutter/material.dart';
import 'package:in_app_webview_flutter/flutter_inappwebview.dart';

import '../../core/app_config.dart';
import '../../core/http_session.dart';

/// 站点启用阿里云 ESA 滑块验证时的应用内验证页。
///
/// 站点对未放行的请求会返回一个交互式滑块页面，只有真人在浏览器里滑动后
/// 才会下发放行 Cookie。这里用内嵌 WebView 打开验证页（提前带上登录 Cookie，
/// 避免验证通过后掉登录态），滑过之后把 WebView 里的 Cookie 同步回
/// [HttpSession] 并关闭页面，调用方随后带着新 Cookie 自动重试原请求。
class SecurityVerificationPage extends StatefulWidget {
  const SecurityVerificationPage({super.key, this.entryUrl});

  /// 验证入口地址；默认打开站点首页，避免直接落在附件下载等有副作用的地址。
  final String? entryUrl;

  @override
  State<SecurityVerificationPage> createState() => _SecurityVerificationPageState();
}

class _SecurityVerificationPageState extends State<SecurityVerificationPage> {
  InAppWebViewController? _controller;
  bool _cookiesSynced = false;
  bool _finished = false;
  bool _loading = true;
  String _hint = '正在加载安全验证…';

  @override
  void initState() {
    super.initState();
    unawaited(_syncCookiesToWebView());
  }

  Future<void> _syncCookiesToWebView() async {
    try {
      final raw = HttpSession.instance.cookieHeader;
      if (raw.isNotEmpty) {
        final manager = CookieManager.instance();
        for (final part in raw.split(';')) {
          final eq = part.indexOf('=');
          if (eq <= 0) continue;
          final name = part.substring(0, eq).trim();
          final value = part.substring(eq + 1).trim();
          if (name.isEmpty || value.isEmpty) continue;
          await manager.setCookie(
            url: WebUri(AppConfig.base),
            name: name,
            value: value,
            path: '/',
          );
        }
      }
    } catch (_) {
      // 同步失败时照常加载验证页。
    }
    if (mounted) setState(() => _cookiesSynced = true);
  }

  /// 把 WebView 的 Cookie（含验证通过后站点下发的放行 Cookie）同步回原生会话。
  Future<void> _harvestCookies() async {
    try {
      final cookies = await CookieManager.instance().getCookies(url: WebUri(AppConfig.base));
      for (final cookie in cookies) {
        if (cookie.name.isEmpty || cookie.value.isEmpty) continue;
        HttpSession.instance.setCookie(cookie.name, cookie.value);
      }
    } catch (_) {
      // 读取失败时保留原有 Cookie。
    }
  }

  Future<void> _finish() async {
    if (_finished) return;
    _finished = true;
    await _harvestCookies();
    if (mounted) Navigator.of(context).pop(true);
  }

  Future<void> _onLoadStop(InAppWebViewController controller, WebUri? url) async {
    if (_finished) return;
    final uri = Uri.tryParse(url?.toString() ?? '');
    if (uri == null || !AppConfig.isForumHost(uri.host)) return;
    var stillCaptcha = false;
    try {
      final result = await controller.evaluateJavascript(
        source: "!!document.getElementById('renderData') || !!document.getElementById('captcha-element')",
      );
      stillCaptcha = result == true || '$result' == 'true';
    } catch (_) {
      // 页面里没有可执行环境时按验证完成处理，交给后面的 Cookie 判断。
    }
    if (stillCaptcha) {
      if (mounted) setState(() => _hint = '请拖动滑块完成真人验证，通过后会自动继续');
      return;
    }
    await _finish();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final entry = widget.entryUrl ?? '${AppConfig.base}forum.php?mobile=2';
    return Scaffold(
      appBar: AppBar(
        title: const Text('安全验证'),
        actions: [
          IconButton(
            tooltip: '刷新验证页',
            onPressed: () => _controller?.reload(),
            icon: const Icon(Icons.refresh_rounded),
          ),
          TextButton(
            onPressed: _finish,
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
                    initialUrlRequest: URLRequest(url: WebUri(entry)),
                    initialSettings: InAppWebViewSettings(
                      javaScriptEnabled: true,
                      domStorageEnabled: true,
                      thirdPartyCookiesEnabled: true,
                      supportMultipleWindows: false,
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
