import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mt_forum/core/http_session.dart';
import 'package:mt_forum/core/waf_solver.dart';

/// 把发往论坛域名的请求转到本地临时服务，Cookie 逻辑仍按真实域名走。
class _TestOverrides extends HttpOverrides {
  static int port = 0;
  static late HttpClient inner;

  @override
  HttpClient createHttpClient(SecurityContext? context) => _TestClient(inner);
}

class _TestClient implements HttpClient {
  _TestClient(this._inner);

  final HttpClient _inner;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    if (url.host == 'bbs.binmt.cc') {
      final suffix = url.query.isEmpty ? '' : '?${url.query}';
      return _inner.openUrl(method, Uri.parse('http://127.0.0.1:${_TestOverrides.port}${url.path}$suffix'));
    }
    return _inner.openUrl(method, url);
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const String _captchaHtml = '''
<!doctypehtml><meta charset="UTF-8"><title></title>
<div id="captcha-element"></div>
<textarea id="renderData" style="display:none">var requestInfo = {"type":"GET","token":"t","sceneId":"s"};</textarea>
<script src="//o.alicdn.com/captcha-frontend/aliyunCaptcha/AliyunCaptcha.js"></script>
<script>function initCaptcha(){initAliyunCaptcha({});}</script>
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // 先拿到真实 HttpClient，再挂重定向 override，避免 createHttpClient 里递归。
  HttpOverrides.global = null;
  _TestOverrides.inner = HttpClient();
  HttpOverrides.global = _TestOverrides();

  group('WafSolver.isInteractiveChallenge', () {
    test('识别阿里云 ESA 滑块验证页', () {
      expect(WafSolver.isInteractiveChallenge(_captchaHtml), isTrue);
      expect(WafSolver.isInteractiveChallenge('<html><body>帖子正文</body></html>'), isFalse);
      expect(
        WafSolver.isInteractiveChallenge("<html><script>var arg1='0123456789abcdef0123456789abcdef01234567';</script></html>"),
        isFalse,
      );
    });
  });

  group('HttpSession 滑块验证', () {
    test('遇到验证页时触发验证、同步 Cookie 并自动重试原请求', () async {
      var captchaServed = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      _TestOverrides.port = server.port;
      server.listen((req) async {
        final cookie = req.headers.value('cookie') ?? '';
        if (cookie.contains('waf_pass=ok')) {
          req.response.headers.contentType = ContentType.html;
          req.response.write('<html><body>thread-list-ok</body></html>');
        } else {
          captchaServed++;
          req.response.headers.contentType = ContentType.html;
          req.response.write(_captchaHtml);
        }
        await req.response.close();
      });
      var handlerCalls = 0;
      HttpSession.instance.verificationHandler = () async {
        handlerCalls++;
        // 模拟 WebView 验证通过后站点下发的放行 Cookie 被同步回来。
        HttpSession.instance.setCookie('waf_pass', 'ok');
        return true;
      };
      try {
        final result = await HttpSession.instance.get('https://bbs.binmt.cc/forum.php?mobile=2');
        expect(result.body, contains('thread-list-ok'));
        expect(captchaServed, 1);
        expect(handlerCalls, 1);
        expect(HttpSession.instance.cookie('waf_pass'), 'ok');
      } finally {
        HttpSession.instance.verificationHandler = null;
        HttpSession.instance.removeCookie('waf_pass');
        await server.close(force: true);
      }
    });

    test('验证通过后仍被验证页拦住时触发无效标记并最终报错', () async {
      var captchaServed = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      _TestOverrides.port = server.port;
      server.listen((req) async {
        captchaServed++;
        req.response.headers.contentType = ContentType.html;
        req.response.write(_captchaHtml);
        await req.response.close();
      });
      var handlerCalls = 0;
      var ineffectiveCalls = 0;
      HttpSession.instance.verificationHandler = () async {
        handlerCalls++;
        return true;
      };
      HttpSession.instance.onVerificationIneffective = () => ineffectiveCalls++;
      try {
        await HttpSession.instance.get('https://bbs.binmt.cc/forum.php?mobile=2');
        fail('应当抛出 SiteException');
      } on SiteException catch (e) {
        expect(e.message, contains('安全验证'));
        expect(captchaServed, 3);
        expect(handlerCalls, 2);
        expect(ineffectiveCalls, 1);
      } finally {
        HttpSession.instance.verificationHandler = null;
        HttpSession.instance.onVerificationIneffective = null;
        await server.close(force: true);
      }
    });

    test('用户取消验证时给出明确提示', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      _TestOverrides.port = server.port;
      server.listen((req) async {
        req.response.headers.contentType = ContentType.html;
        req.response.write(_captchaHtml);
        await req.response.close();
      });
      HttpSession.instance.verificationHandler = () async => false;
      try {
        await HttpSession.instance.get('https://bbs.binmt.cc/forum.php?mobile=2');
        fail('应当抛出 SiteException');
      } on SiteException catch (e) {
        expect(e.message, contains('安全验证'));
      } finally {
        HttpSession.instance.verificationHandler = null;
        await server.close(force: true);
      }
    });

    test('并发请求共用同一次验证，不会连续弹出多个验证页', () async {
      var calls = 0;
      final gate = Completer<bool>();
      HttpSession.instance.verificationHandler = () {
        calls++;
        return gate.future;
      };
      try {
        final first = HttpSession.instance.completeVerification();
        final second = HttpSession.instance.completeVerification();
        expect(calls, 1);
        gate.complete(true);
        expect(await first, isTrue);
        expect(await second, isTrue);
      } finally {
        HttpSession.instance.verificationHandler = null;
      }
    });

    test('冷启动并发请求晚拿到验证页时复用同伴结果，不再重复拉起验证', () async {
      HttpSession.instance.removeCookie('waf_pass');
      final release = Completer<void>();
      var slowMode = false;
      var handlerCalls = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      _TestOverrides.port = server.port;
      server.listen((req) async {
        final cookie = req.headers.value('cookie') ?? '';
        if (cookie.contains('waf_pass=ok')) {
          req.response.write('<html><body>thread-list-ok</body></html>');
          await req.response.close();
          return;
        }
        if (slowMode) {
          // 模拟慢响应：请求发出时未带放行 Cookie，但等验证完成后才拿到验证页。
          await release.future;
        }
        req.response.headers.contentType = ContentType.html;
        req.response.write(_captchaHtml);
        await req.response.close();
      });

      late Future<List<Future<HttpResult>>> slowRequests;
      HttpSession.instance.verificationHandler = () {
        handlerCalls++;
        slowMode = true;
        // 在放行 Cookie 同步前发出两个并发请求，模拟首屏/公告/资料同时撞验证。
        slowRequests = Future.value([
          HttpSession.instance.get('https://bbs.binmt.cc/forum.php?mod=guide&mobile=2'),
          HttpSession.instance.get('https://bbs.binmt.cc/forum.php?mod=forumdisplay&mobile=2'),
        ]);
        HttpSession.instance.setCookie('waf_pass', 'ok');
        // 等 completeVerification 的 epoch 递增后再放开慢响应。
        Future<void>.delayed(const Duration(milliseconds: 120), () {
          if (!release.isCompleted) release.complete();
        });
        return Future<bool>.value(true);
      };
      try {
        final first = await HttpSession.instance.get('https://bbs.binmt.cc/forum.php?mobile=2');
        expect(first.body, contains('thread-list-ok'));
        final slow = await slowRequests;
        for (final future in slow) {
          final result = await future;
          expect(result.body, contains('thread-list-ok'));
        }
        expect(handlerCalls, 1, reason: '并发验证结果应被复用，不能反复拉起后台 WebView');
      } finally {
        HttpSession.instance.verificationHandler = null;
        HttpSession.instance.removeCookie('waf_pass');
        if (!release.isCompleted) release.complete();
        await server.close(force: true);
      }
    });
  });
}
