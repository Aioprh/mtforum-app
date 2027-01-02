import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mt_forum/core/forum_link.dart';
import 'package:mt_forum/core/http_session.dart';
import 'package:mt_forum/services/download_manager.dart';
import 'package:mt_forum/ui/widgets/post_html_view.dart';
import 'package:mt_forum/ui/widgets/smart_image.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

  setUp(() async {
    // flutter_test 默认把所有 HttpClient 请求改成 400，集成测试恢复真实网络栈。
    HttpOverrides.global = null;
    tempDir = await Directory.systemTemp.createTemp('mt_dl_test_');
    SharedPreferences.setMockInitialValues(<String, Object>{});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (call) async {
      if (call.method == 'getApplicationDocumentsDirectory') return tempDir.path;
      return null;
    });
    DownloadManager.instance.records.clear();
    DownloadManager.instance.initialized = false;
  });

  tearDown(() async {
    HttpOverrides.global = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  /// 让测试里发往 bbs.binmt.cc 的请求落到本地临时服务上，Cookie 逻辑按真实域名走。
  Future<T> withLocalServer<T>(
    Future<void> Function(HttpRequest request) handler,
    Future<T> Function(int port) body,
  ) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      try {
        await handler(req);
      } catch (_) {
        await req.response.close();
      }
    });
    // 在 override 生效前预建真实底层 client，避免回调里 new HttpClient() 递归。
    final inner = HttpClient();
    HttpOverrides.global = _RedirectOverrides(server.port, inner);
    try {
      return await body(server.port);
    } finally {
      HttpOverrides.global = null;
      inner.close(force: true);
      await server.close(force: true);
    }
  }

  group('文件名与链接识别', () {
    test('Content-Disposition 解析 UTF-8 filename* 与普通 filename', () {
      expect(
        filenameFromContentDisposition(
          "attachment; filename=\"fallback.txt\"; filename*=UTF-8''%E9%80%97%E9%9F%B3.txt",
        ),
        '逗音.txt',
      );
      expect(filenameFromContentDisposition('attachment; filename="a b.zip"'), 'a b.zip');
      expect(filenameFromContentDisposition('inline'), isNull);
    });

    test('forum.php 不被当成附件文件名', () {
      final uri = Uri.parse('https://bbs.binmt.cc/forum.php?mod=attachment&aid=123');
      expect(resolveDownloadFilename(uri: uri), isNull);
      expect(
        resolveDownloadFilename(uri: uri, suggestedFilename: 'forum.php'),
        isNull,
      );
      expect(
        resolveDownloadFilename(uri: uri, contentDisposition: 'attachment; filename="skill.zip"'),
        'skill.zip',
      );
    });

    test('isAttachmentDownloadUrl 只认同站附件地址', () {
      expect(isAttachmentDownloadUrl('forum.php?mod=attachment&amp;aid=99'), isTrue);
      expect(isAttachmentDownloadUrl('https://bbs.binmt.cc/forum.php?mod=attachment&aid=abc'), isTrue);
      expect(isAttachmentDownloadUrl('https://bbs.binmt.cc/forum.php?mod=viewthread&tid=1'), isFalse);
      expect(isAttachmentDownloadUrl('https://evil.example.com/forum.php?mod=attachment&aid=1'), isFalse);
    });
  });

  group('DownloadManager 下载', () {
    test('跟随 302、携带论坛登录 Cookie 并按 Content-Disposition 存中文文件名', () async {
      final receivedCookies = <String>[];
      await withLocalServer((req) async {
        receivedCookies.add(req.headers.value('cookie') ?? '');
        if (req.uri.path == '/forum.php') {
          req.response.statusCode = 302;
          req.response.headers.set('Location', '/files/actual.bin');
        } else {
          req.response.headers.contentType = ContentType.binary;
          req.response.headers.set(
            'Content-Disposition',
            "attachment; filename*=UTF-8''%E9%80%97%E9%9F%B3%E5%B0%8F%E8%83%BD%E6%89%8B.txt",
          );
          req.response.add(utf8.encode('hello-attach-46bytes'));
        }
        await req.response.close();
      }, (port) async {
        HttpSession.instance.setCookie('test_auth', 'token123');
        final record = await DownloadManager.instance.download(
          'https://bbs.binmt.cc/forum.php?mod=attachment&aid=100',
        );
        expect(record.status, 'completed');
        expect(record.name, '逗音小能手.txt');
        expect(await File(record.path).readAsString(), 'hello-attach-46bytes');
        expect(receivedCookies.last, contains('test_auth=token123'));
      });
    });

    test('扣积分附件：跟随 attachcredit 提示页里的 ck 下载链接', () async {
      final requested = <String>[];
      await withLocalServer((req) async {
        requested.add(req.uri.toString());
        final query = req.uri.queryParameters;
        if (query['mod'] == 'attachment' && query['ck'] == null) {
          // Discuz 对扣积分附件会先 302 到扣积分跳转页。
          req.response.statusCode = 302;
          req.response.headers.set(
            'Location',
            'forum.php?mod=misc&action=attachcredit&aid=888&formhash=fh123',
          );
        } else if (query['action'] == 'attachcredit') {
          req.response.headers.contentType = ContentType.html;
          req.response.write('''
<!DOCTYPE html><html><head><title>提示信息 - MT论坛</title></head><body>
<div id="loading">数据加载中...</div>
<div class="jump_c">
  <p>您的 金币 -1 ，现在将开始下载“逗音小能手复活.txt”</p>
  <p><a href="forum.php?mod=attachment&amp;aid=ODY4fGFiY2R8MTIzfDB8MA&amp;ck=abcdef12&amp;mobile=2" class="grey">如果您的浏览器没有自动跳转，请点击此链接</a></p>
</div>
<div class="user">1 Aiopr·皇者 Lv.6</div>
</body></html>''');
        } else if (query['ck'] == 'abcdef12') {
          req.response.headers.contentType = ContentType.binary;
          req.response.headers.set(
            'Content-Disposition',
            "attachment; filename*=UTF-8''%E9%80%97%E9%9F%B3%E5%B0%8F%E8%83%BD%E6%89%8B%E5%A4%8D%E6%B4%BB.txt",
          );
          req.response.add(utf8.encode('discuz-credit-ok'));
        } else {
          req.response.statusCode = 404;
        }
        await req.response.close();
      }, (port) async {
        HttpSession.instance.setCookie('test_auth', 'token123');
        final record = await DownloadManager.instance.download(
          'https://bbs.binmt.cc/forum.php?mod=attachment&aid=k8k4fGFiY2R8MTIzfDB8MA',
        );
        expect(record.status, 'completed');
        expect(record.name, '逗音小能手复活.txt');
        expect(await File(record.path).readAsString(), 'discuz-credit-ok');
        expect(requested.length, greaterThanOrEqualTo(3));
      });
    });

    test('提示页用 JS 跳转也能跟随到真实附件', () async {
      await withLocalServer((req) async {
        final query = req.uri.queryParameters;
        if (query['mod'] == 'attachment' && query['ck'] == null) {
          req.response.headers.contentType = ContentType.html;
          req.response.write('''
<html><head><title>提示信息 - MT论坛</title></head><body>
<div class="jump_c"><p>您的 金币 -1 ，现在将开始下载“demo.bin”</p></div>
<script type="text/javascript">
  setTimeout("window.location.href ='forum.php?mod=attachment&aid=jsAid&ck=jsck99&mobile=2';", 3000);
</script></body></html>''');
        } else if (query['ck'] == 'jsck99') {
          req.response.headers.contentType = ContentType.binary;
          req.response.headers.set('Content-Disposition', 'attachment; filename="demo.bin"');
          req.response.add(utf8.encode('js-redirect-ok'));
        } else {
          req.response.statusCode = 404;
        }
        await req.response.close();
      }, (port) async {
        final record = await DownloadManager.instance.download(
          'https://bbs.binmt.cc/forum.php?mod=attachment&aid=jsAid',
        );
        expect(record.name, 'demo.bin');
        expect(await File(record.path).readAsString(), 'js-redirect-ok');
      });
    });

    test('遇到新版滑块验证页时触发验证并带放行 Cookie 重试下载', () async {
      var captchaServed = 0;
      await withLocalServer((req) async {
        final cookie = req.headers.value('cookie') ?? '';
        if (cookie.contains('waf_pass=ok')) {
          req.response.headers.contentType = ContentType.binary;
          req.response.headers.set('Content-Disposition', 'attachment; filename="after-captcha.txt"');
          req.response.add(utf8.encode('captcha-passed-content'));
        } else {
          captchaServed++;
          req.response.headers.contentType = ContentType.html;
          req.response.write('''
<!doctypehtml><meta charset="UTF-8"><title></title>
<div id="captcha-element"></div>
<textarea id="renderData" style="display:none">var requestInfo = {"type":"GET","token":"t","sceneId":"s"};</textarea>
<script src="//o.alicdn.com/captcha-frontend/aliyunCaptcha/AliyunCaptcha.js"></script>
''');
        }
        await req.response.close();
      }, (port) async {
        HttpSession.instance.verificationHandler = () async {
          HttpSession.instance.setCookie('waf_pass', 'ok');
          return true;
        };
        try {
          final record = await DownloadManager.instance.download(
            'https://bbs.binmt.cc/forum.php?mod=attachment&aid=cap1',
          );
          expect(record.status, 'completed');
          expect(record.name, 'after-captcha.txt');
          expect(await File(record.path).readAsString(), 'captcha-passed-content');
          expect(captchaServed, 1);
        } finally {
          HttpSession.instance.verificationHandler = null;
          HttpSession.instance.removeCookie('waf_pass');
        }
      });
    });

    test('遇到 acw_sc__v2 挑战自动求解 Cookie 后重试', () async {
      var sawSolvedCookie = false;
      HttpSession.instance.removeCookie('acw_sc__v2');
      await withLocalServer((req) async {
        final cookie = req.headers.value('cookie') ?? '';
        if (cookie.contains('acw_sc__v2=6b37cbb1840ecdcd0d0e1019114c4faf61d1206f')) {
          sawSolvedCookie = true;
          req.response.headers.contentType = ContentType.binary;
          req.response.add(utf8.encode('binary-body'));
        } else {
          req.response.headers.contentType = ContentType.html;
          req.response.write("<html><script>var arg1='D25F61AA48B1B25C41841CB70FD136B4D2BA311A';</script></html>");
        }
        await req.response.close();
      }, (port) async {
        final record = await DownloadManager.instance.download(
          'https://bbs.binmt.cc/forum.php?mod=attachment&aid=200',
        );
        expect(sawSolvedCookie, isTrue);
        expect(await File(record.path).readAsString(), 'binary-body');
      });
    });

    test('返回登录提示 HTML 时判失败且不落盘成假附件', () async {
      await withLocalServer((req) async {
        req.response.headers.contentType = ContentType.html;
        req.response.write('<html><body><div class="comiis_message">您需要登录才可以下载或查看</div></body></html>');
        await req.response.close();
      }, (port) async {
        Object? caught;
        try {
          await DownloadManager.instance.download(
            'https://bbs.binmt.cc/forum.php?mod=attachment&aid=300',
          );
        } catch (e) {
          caught = e;
        }
        expect(caught, isA<HttpException>());
        expect((caught as HttpException).message, contains('登录'));
        expect(DownloadManager.instance.records, isEmpty);
        final dir = Directory('${tempDir.path}/downloads');
        final files = await dir.exists() ? await dir.list().toList() : const [];
        expect(files, isEmpty, reason: '失败时不应留下假附件文件');
      });
    });
  });

  group('PostHtmlView 附件卡片', () {
    testWidgets('文件类型图标不铺成正文大图，点击卡片触发下载', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);

      final server = (await tester.runAsync(
        () => HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      ))!;
      server.listen((req) async {
        req.response.headers.contentType = ContentType.binary;
        req.response.headers.set('Content-Disposition', 'attachment; filename="demo.txt"');
        req.response.add(utf8.encode('card-download-ok'));
        await req.response.close();
      });
      final inner = HttpClient();
      HttpOverrides.global = _RedirectOverrides(server.port, inner);
      addTearDown(() async {
        HttpOverrides.global = null;
        inner.close(force: true);
        await server.close(force: true);
      });

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PostHtmlView(
              html: '''
                <a href="https://bbs.binmt.cc/forum.php?mod=attachment&amp;aid=888">
                  <img src="https://cdn.binmt.cc/static/image/filetype/txt.gif">
                  <span>逗音小能手复活.txt</span>
                  <span>昨天 22:54上传</span>
                  <p>46 Bytes , 下载次数: 22, 下载积分: 金币 -1</p>
                </a>
              ''',
            ),
          ),
        ),
      ));
      await tester.pump();

      // 文件类型小图标不应被当成正文图片渲染成 SmartImage。
      expect(find.byType(SmartImage), findsNothing);
      expect(find.text('逗音小能手复活.txt'), findsOneWidget);
      expect(find.textContaining('46 Bytes'), findsOneWidget);

      await tester.tap(find.text('逗音小能手复活.txt'));
      await tester.pump();
      expect(find.text('开始下载：逗音小能手复活.txt'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 12));
    }, timeout: const Timeout(Duration(seconds: 30)));

    testWidgets('包裹正文照片的图片附件链接仍按大图渲染', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);

      final png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==');
      final server = (await tester.runAsync(
        () => HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      ))!;
      server.listen((req) async {
        req.response.headers.contentType = ContentType('image', 'png');
        req.response.add(png);
        await req.response.close();
      });
      addTearDown(() => server.close(force: true));

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: PostHtmlView(
            html: '<a href="forum.php?mod=attachment&amp;aid=1&noupdate=yes">'
                '<img src="http://127.0.0.1:${server.port}/photo.jpg"></a>',
          ),
        ),
      ));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pump();
      expect(find.byType(SmartImage), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    }, timeout: const Timeout(Duration(seconds: 20)));
  });
}

class _RedirectOverrides extends HttpOverrides {
  _RedirectOverrides(this.port, this.inner);

  final int port;
  final HttpClient inner;

  @override
  HttpClient createHttpClient(SecurityContext? context) => _RedirectHttpClient(port, inner);
}

class _RedirectHttpClient implements HttpClient {
  _RedirectHttpClient(this.port, this._inner);

  final int port;
  final HttpClient _inner;

  @override
  Future<HttpClientRequest> getUrl(Uri url) {
    if (url.host == 'bbs.binmt.cc' || url.host == 'cdn.binmt.cc') {
      final suffix = url.query.isEmpty ? '' : '?${url.query}';
      return _inner.getUrl(Uri.parse('http://127.0.0.1:$port${url.path}$suffix'));
    }
    return _inner.getUrl(url);
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName}');
}
