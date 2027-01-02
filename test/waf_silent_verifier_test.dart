import 'dart:async';

import 'package:flutter/services.dart';
import 'package:in_app_webview_flutter/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mt_forum/core/http_session.dart';
import 'package:mt_forum/core/native_bridge.dart';
import 'package:mt_forum/services/silent_waf_verifier.dart';
import 'package:mt_forum/services/waf_verification_helper.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WAF 静默验证辅助函数', () {
    test('buildVerificationUrl 保留原查询参数并追加标记', () {
      final url = buildVerificationUrl(
        'https://bbs.binmt.cc/forum.php?mobile=2',
        'mt_silent',
        'abc123',
      );
      final uri = Uri.parse(url);
      expect(uri.queryParameters['mobile'], '2');
      expect(uri.queryParameters['mt_silent'], 'abc123');

      final url2 = buildVerificationUrl(url, 'mt_silent', 'abc123');
      expect(url2, url);
    });

    test('parseWafPageState 正确解析普通页与滑块就绪页', () {
      final normal = parseWafPageState(
        '{"url":"https://bbs.binmt.cc/forum.php?mobile=2","captcha":false,"sliderReady":false}',
        readyStateOk: true,
      )!;
      expect(normal.isCaptcha, isFalse);
      expect(normal.sliderReady, isFalse);

      final slider = parseWafPageState(
        '{"url":"https://bbs.binmt.cc/forum.php?mobile=2","captcha":true,"sliderReady":true,"x":66,"y":424,"dist":279,"dpr":3}',
        readyStateOk: true,
      )!;
      expect(slider.isCaptcha, isTrue);
      expect(slider.sliderReady, isTrue);
      expect(slider.centerX, 66);
      expect(slider.travel, 279);
      expect(slider.dpr, 3);

      // about:blank 或空结果视为尚未就绪，不能误判成「已通过」。
      expect(parseWafPageState('{"url":"about:blank","captcha":false}', readyStateOk: true), isNull);
      expect(parseWafPageState('', readyStateOk: true), isNull);
      expect(parseWafPageState('not-json', readyStateOk: true), isNull);
    });

    test('滑块正在动画中（left 非零）时不重复起拖', () {
      final state = parseWafPageState(
        '{"url":"https://bbs.binmt.cc/forum.php","captcha":true,"sliderReady":false,"x":200,"y":400,"dist":279,"dpr":2.75}',
        readyStateOk: true,
      )!;
      expect(state.sliderReady, isFalse);
    });

    test('dragWebViewSlider 通过原生通道传递正确参数', () async {
      const channel = MethodChannel('cc.binmt.mt_forum/native');
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });
      addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null));

      final ok = await NativeBridge.dragWebViewSlider(
        marker: 'mt_silent=t1',
        startX: 60,
        startY: 420,
        distance: 279,
        scale: 3,
      );
      expect(ok, isTrue);
      expect(calls, hasLength(1));
      expect(calls.single.method, 'dragWebViewSlider');
      final args = calls.single.arguments as Map;
      expect(args['marker'], 'mt_silent=t1');
      expect(args['distance'], 279);
      expect(args['scale'], 3);
    });

    test('markIneffective 后冷却期内直接跳过静默尝试', () async {
      SilentWafVerifier.instance.resetForTest();
      SilentWafVerifier.instance.markIneffective();
      expect(await SilentWafVerifier.instance.attempt(), isFalse);
      SilentWafVerifier.instance.resetForTest();
    });

    test('非 Android 平台或未挂载静默层时 attempt 安全返回 false', () async {
      // 测试宿主是 Linux，Platform.isAndroid 为 false，直接短路返回 false。
      expect(await SilentWafVerifier.instance.attempt(), isFalse);
    });

    test('收 WebView Cookie 不调用会永久挂起的 flush，并合并域 Cookie', () async {
      InAppWebViewPlatform.instance ??= _FakeInAppWebViewPlatform();
      final fake = _FakeInAppWebViewPlatform.cookieManager;
      addTearDown(() {
        HttpSession.instance
          ..removeCookie('acw_tc')
          ..removeCookie('cdn_sec_tc')
          ..removeCookie('isg');
      });

      final count = await harvestWebViewCookiesToSession()
          .timeout(const Duration(seconds: 5));
      expect(count, greaterThanOrEqualTo(2));
      expect(HttpSession.instance.cookie('acw_tc'), 'pass123');
      expect(HttpSession.instance.cookie('cdn_sec_tc'), 'sec456');
      expect(HttpSession.instance.cookie('isg'), 'domain789');
      // 插件真实实现里 flush 永远不会回调，这里确认我们不再调用它。
      expect(fake.flushCalls, 0);
    });
  });
}


class _FakeCookieManager extends PlatformCookieManager {
  _FakeCookieManager()
      : super.implementation(const PlatformCookieManagerCreationParams());

  int flushCalls = 0;

  @override
  Future<List<Cookie>> getCookies({
    required WebUri url,
    PlatformInAppWebViewController? iosBelow11WebViewController,
    PlatformInAppWebViewController? webViewController,
  }) async {
    return [
      Cookie(name: 'acw_tc', value: 'pass123', domain: 'bbs.binmt.cc', path: '/'),
      Cookie(name: 'cdn_sec_tc', value: 'sec456', domain: 'bbs.binmt.cc', path: '/'),
    ];
  }

  @override
  Future<List<Cookie>> getAllCookies() async {
    return [
      Cookie(name: 'isg', value: 'domain789', domain: '.binmt.cc', path: '/'),
    ];
  }

  @override
  Future<void> flush() {
    flushCalls++;
    // 模拟插件安卓侧 MyCookieManager.flush 不回调导致 Dart 永久挂起。
    return Completer<void>().future;
  }
}

class _FakeInAppWebViewPlatform extends InAppWebViewPlatform {
  static final _FakeCookieManager cookieManager = _FakeCookieManager();

  @override
  PlatformCookieManager createPlatformCookieManager(
    PlatformCookieManagerCreationParams params,
  ) =>
      cookieManager;

  @override
  PlatformCookieManager createPlatformCookieManagerStatic() => cookieManager;
}
