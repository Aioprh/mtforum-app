import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:in_app_webview_flutter/flutter_inappwebview.dart';

import '../core/app_config.dart';
import 'waf_verification_helper.dart';

/// 后台静默完成阿里云 ESA 滑块验证。
///
/// 使用 [HeadlessInAppWebView] 在原生层创建一个不可见的 WebView：它不经过
/// Flutter PlatformView，完全不参与 Flutter 渲染/合成，因此不会在冷启动
/// 时因为隐藏平台视图导致画面冻结或卡死。流程：
/// 1. 把 [HttpSession] 的登录 Cookie 同步进 WebView；
/// 2. 加载带唯一标记的验证入口地址；
/// 3. 若出现滑块，通过原生 MotionEvent 自动拖动（最多 2 次）；
/// 4. 页面回到正常内容后收回全部 binmt.cc Cookie 并销毁后台 WebView。
class SilentWafVerifier {
  SilentWafVerifier._();

  static final SilentWafVerifier instance = SilentWafVerifier._();

  final Random _random = Random();
  Future<bool>? _inFlight;

  /// 自动验证刚成功、紧接着原请求又被验证页拦住时，用冷却期直接走可见验证页。
  DateTime? _skipSilentUntil;

  /// 标记「静默验证拿到的放行状态对原生请求无效」，短时间内不再重复静默尝试。
  void markIneffective() {
    _skipSilentUntil = DateTime.now().add(const Duration(seconds: 120));
  }

  @visibleForTesting
  void resetForTest() {
    _inFlight = null;
    _skipSilentUntil = null;
  }

  /// 尝试在后台（不弹任何可见页面）完成验证。
  ///
  /// 成功返回 true；风控坚持要人工滑块、超时、处于冷却期或非 Android 平台时
  /// 返回 false，调用方再决定是否弹出人工验证页兜底。
  Future<bool> attempt() {
    if (!Platform.isAndroid) return Future<bool>.value(false);
    final skipUntil = _skipSilentUntil;
    if (skipUntil != null && DateTime.now().isBefore(skipUntil)) {
      return Future<bool>.value(false);
    }
    return _inFlight ??= _run()
        .timeout(const Duration(seconds: 10), onTimeout: () => false)
        .catchError((_) => false)
        .whenComplete(() => _inFlight = null);
  }

  Future<bool> _run() async {
    HeadlessInAppWebView? headless;
    final token = '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
        '${_random.nextInt(1 << 20).toRadixString(36)}';
    final marker = 'mt_silent=$token';
    final entryUrl = buildVerificationUrl(
      '${AppConfig.base}forum.php?mobile=2',
      'mt_silent',
      token,
    );

    try {
      await syncSessionCookiesToWebView().timeout(const Duration(seconds: 2));

      headless = HeadlessInAppWebView(
        // 手机 H5 模板宽度约 360~412dp，这里给 390x740dp 足够放下 320px 滑块。
        initialSize: const Size(390, 740),
        initialSettings: InAppWebViewSettings(
          javaScriptEnabled: true,
          domStorageEnabled: true,
          thirdPartyCookiesEnabled: true,
          supportMultipleWindows: false,
          userAgent: AppConfig.userAgent,
        ),
        initialUrlRequest: URLRequest(url: WebUri(entryUrl)),
      );
      await headless.run().timeout(const Duration(seconds: 3));

      final deadline = DateTime.now().add(const Duration(seconds: 8));
      var dragCount = 0;
      var cleanObservations = 0;

      while (DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 550));
        final controller = headless.webViewController;
        if (controller == null) continue;

        WafSliderGeometry? state;
        try {
          final raw = await controller
              .evaluateJavascript(source: kWafPageStateJs)
              .timeout(const Duration(seconds: 2));
          state = parseWafPageState(raw, readyStateOk: true);
        } catch (_) {
          continue;
        }
        if (state == null) continue;

        if (!state.isCaptcha) {
          cleanObservations++;
          // 连续两次（间隔约 1.1 秒）都不是验证页，说明已放行并跳回正文页。
          if (cleanObservations >= 2) {
            await harvestWebViewCookiesToSession()
                .timeout(const Duration(seconds: 2))
                .catchError((_) => 0);
            return true;
          }
          continue;
        }
        cleanObservations = 0;

        if (state.sliderReady && dragCount < 2) {
          dragCount++;
          await tryAutoDragOnce(controller, marker);
          await Future<void>.delayed(const Duration(milliseconds: 2200));
        }
      }

      // 超时前最后再收一次 Cookie，避免最后一次拖动刚通过就被放弃。
      await harvestWebViewCookiesToSession()
          .timeout(const Duration(seconds: 2))
          .catchError((_) => 0);
      return false;
    } catch (_) {
      return false;
    } finally {
      final target = headless;
      if (target != null) {
        unawaited(
          target
              .dispose()
              .timeout(const Duration(seconds: 2))
              .catchError((_) {}),
        );
      }
    }
  }
}
