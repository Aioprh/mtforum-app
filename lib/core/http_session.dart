import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'app_config.dart';
import 'waf_solver.dart';

class SiteException implements Exception {
  SiteException(this.message, {this.code});
  final String message;
  final int? code;

  @override
  String toString() => message;
}

class HttpResult {
  HttpResult(this.statusCode, this.body, this.uri, this.headers);

  final int statusCode;
  final String body;
  final Uri uri;
  final Map<String, String> headers;

  bool get ok => statusCode >= 200 && statusCode < 400;
}

/// multipart/form-data 上传负载。
class HttpUpload {
  const HttpUpload({
    required this.field,
    required this.filename,
    required this.bytes,
    this.fields = const {},
    this.extraFiles = const [],
  });

  final String field;
  final String filename;
  final List<int> bytes;
  final Map<String, String> fields;

  /// 同一个字段名下的其它文件，多图一起提交时用（Discuz 表单里就是多个
  /// `<input type="file" name="Filedata">`，字段名重复出现）。
  final List<HttpUploadFile> extraFiles;

  Iterable<HttpUploadFile> get allFiles => [
    HttpUploadFile(filename: filename, bytes: bytes),
    ...extraFiles,
  ];
}

class HttpUploadFile {
  const HttpUploadFile({required this.filename, required this.bytes});

  final String filename;
  final List<int> bytes;
}

/// 带 Cookie、重定向、gzip 与 WAF 自动处理的 HTTP 会话。
class HttpSession {
  HttpSession._();

  static final HttpSession instance = HttpSession._();

  static const Duration _timeout = Duration(seconds: 20);
  static const String _cookieKey = 'mt_forum_cookies_v1';

  final http.Client _client = http.Client();
  final Map<String, String> _cookies = <String, String>{};
  SharedPreferences? _prefs;

  /// 新版滑块验证的 UI 回调，由 App 根节点注册；验证完成后应把 WebView
  /// 里的放行 Cookie 同步回本会话。
  Future<bool> Function()? verificationHandler;
  Future<bool>? _verificationInFlight;

  /// 每完成一次有效验证就递增。冷启动会有多个并发请求同时拿到验证页 HTML，
  /// 晚返回的那几个用这个序号判断「放行 Cookie 已经由同伴同步好了」，
  /// 直接重试即可，不必再拉起一次后台 WebView 或弹第二层验证页。
  int _verificationEpoch = 0;

  /// 刚刚验证通过但同一请求又被验证页拦住时回调（由静默验证器注册），
  /// 用于短时间内不再重复尝试后台静默验证。
  void Function()? onVerificationIneffective;

  /// 触发一次交互式安全验证；并发请求共用同一次验证，避免连续弹出多个页面。
  Future<bool> completeVerification() {
    final handler = verificationHandler;
    if (handler == null) return Future<bool>.value(false);
    return _verificationInFlight ??= Future<bool>.sync(handler)
        .then((passed) {
          if (passed) _verificationEpoch++;
          return passed;
        })
        .catchError((_) => false)
        // 最后一道兜底：正常流程内部都有超时，这里防止任何未知原因让请求
        // 永远挂在验证上（特别是用户把验证页留在后台很久的情况）。
        .timeout(const Duration(seconds: 90), onTimeout: () => false)
        .whenComplete(() => _verificationInFlight = null);
  }

  static const Set<String> _attributes = {
    'expires', 'path', 'domain', 'max-age', 'httponly', 'secure',
    'samesite', 'priority', 'version', 'comment', 'partitioned',
  };

  Future<void> init() async {
    _prefs ??= await SharedPreferences.getInstance();
    final raw = _prefs!.getString(_cookieKey);
    if (raw == null || raw.isEmpty) return;
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      _cookies
        ..clear()
        ..addAll(map.map((key, value) => MapEntry(key, '$value')));
    } catch (_) {
      // 忽略损坏的缓存。
    }
  }

  void _saveCookies() {
    _prefs?.setString(_cookieKey, jsonEncode(_cookies));
  }

  bool get hasLoginCookie =>
      _cookies.keys.any((key) => key.toLowerCase().endsWith('_auth') && _cookies[key]!.isNotEmpty);

  String get cookieHeader => _cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');

  /// Cookie 条数，给「复制 Cookie」页面显示用。
  int get cookieCount => _cookies.length;

  /// 按名字排序的 Cookie 名，只读快照。
  List<String> get cookieNames => _cookies.keys.toList()..sort();

  String? cookie(String name) => _cookies[name];

  void clear() {
    _cookies.clear();
    _saveCookies();
  }

  void setCookie(String name, String value) {
    _cookies[name] = value;
    _saveCookies();
  }

  void removeCookie(String name) {
    _cookies.remove(name);
    _saveCookies();
  }

  void _absorbCookies(Iterable<String> values) {
    var changed = false;
    for (final header in values) {
      for (final match in RegExp(r'([A-Za-z0-9_\-]+)=([^;,\s]+)').allMatches(header)) {
        final name = match.group(1)!;
        final value = match.group(2)!;
        if (_attributes.contains(name.toLowerCase())) continue;
        if (value == 'deleted') {
          changed = _cookies.remove(name) != null || changed;
        } else {
          _cookies[name] = value;
          changed = true;
        }
      }
    }
    if (changed) _saveCookies();
  }

  Map<String, String> _headers({
    String? referer,
    String? userAgent,
    Map<String, String>? extra,
  }) =>
      {
        'User-Agent': userAgent ?? AppConfig.userAgent,
        'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.6',
        'Accept-Encoding': 'gzip',
        'Cache-Control': 'no-cache',
        'Referer': referer ?? AppConfig.base,
        if (_cookies.isNotEmpty) 'Cookie': cookieHeader,
        ...?extra,
      };

  Future<HttpResult> get(
    String url, {
    Map<String, String>? query,
    String? referer,
    String? userAgent,
    Map<String, String>? headers,
    bool retryWaf = true,
  }) =>
      _request(
        'GET',
        AppConfig.uri(url, query),
        referer: referer,
        userAgent: userAgent,
        headers: headers,
        retryWaf: retryWaf,
      );

  Future<HttpResult> post(
    String url, {
    Map<String, String>? form,
    Map<String, String>? query,
    String? referer,
    String? userAgent,
    Map<String, String>? headers,
  }) =>
      _request(
        'POST',
        AppConfig.uri(url, query),
        form: form,
        referer: referer,
        userAgent: userAgent,
        headers: headers,
      );

  /// 上传单个文件（multipart/form-data），用于论坛附件与图片。
  Future<HttpResult> postFile(
    String url, {
    required String field,
    required String filename,
    required List<int> bytes,
    List<HttpUploadFile> extraFiles = const [],
    Map<String, String>? fields,
    Map<String, String>? query,
    String? referer,
  }) =>
      _request(
        'POST',
        AppConfig.uri(url, query),
        upload: HttpUpload(
          field: field,
          filename: filename,
          bytes: bytes,
          fields: fields ?? const {},
          extraFiles: extraFiles,
        ),
        referer: referer,
      );

  /// 去掉 `mobile` 查询参数。
  ///
  /// Discuz 收到「POST + mobile」时会先把整个请求 302 到 `misc.php?mod=mobile`
  /// （手机版导流页），原来的写操作一行都不执行。2026-11 实测：编辑帖子带
  /// `mobile=2` 提交后跳到「手机版」首页，帖子一个字没变；同样的表单去掉这个
  /// 参数立刻 301 回 `mod=viewthread`，编辑生效。写操作的结果靠落点与提示文本
  /// 判断，用不到手机模板，所以 POST 一律不带它。
  static Uri stripMobile(Uri uri) {
    if (!uri.queryParameters.containsKey('mobile')) return uri;
    final params = Map<String, String>.from(uri.queryParameters)..remove('mobile');
    return Uri(
      scheme: uri.scheme,
      userInfo: uri.userInfo.isEmpty ? null : uri.userInfo,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: uri.path,
      queryParameters: params.isEmpty ? null : params,
      fragment: uri.fragment.isEmpty ? null : uri.fragment,
    );
  }

  /// 单次业务请求的总时限。内部每一跳已有 20 秒超时，但重定向、验证重试
  /// 叠加起来仍可能拖到几分钟；给整条链路封顶，避免首页一直转圈。
  static const Duration _requestTimeout = Duration(seconds: 120);

  Future<HttpResult> _request(
    String method,
    Uri uri, {
    Map<String, String>? form,
    HttpUpload? upload,
    String? referer,
    String? userAgent,
    Map<String, String>? headers,
    bool retryWaf = true,
  }) =>
      _requestLoop(
        method,
        uri,
        form: form,
        upload: upload,
        referer: referer,
        userAgent: userAgent,
        headers: headers,
        retryWaf: retryWaf,
      ).timeout(_requestTimeout, onTimeout: () {
        throw SiteException('请求超时，请稍后重试');
      });

  Future<HttpResult> _requestLoop(
    String method,
    Uri uri, {
    Map<String, String>? form,
    HttpUpload? upload,
    String? referer,
    String? userAgent,
    Map<String, String>? headers,
    bool retryWaf = true,
  }) async {
    final target = method.toUpperCase() == 'POST' ? stripMobile(uri) : uri;
    uri = target;
    var captchaRetries = 0;
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final epochBefore = _verificationEpoch;
        final result = await _send(
          method,
          uri,
          form: form,
          upload: upload,
          referer: referer,
          userAgent: userAgent,
          headers: headers,
        );
        if (WafSolver.isInteractiveChallenge(result.body)) {
          if (_verificationEpoch > epochBefore) {
            // 同时发出的其它请求刚完成验证并同步了放行 Cookie，直接重试本请求。
            attempt--;
            continue;
          }
          if (captchaRetries >= 2) {
            throw SiteException('站点安全验证未通过，请稍后重试', code: result.statusCode);
          }
          if (captchaRetries > 0) onVerificationIneffective?.call();
          captchaRetries++;
          final passed = await completeVerification();
          if (!passed) {
            throw SiteException('站点要求完成安全验证，请在弹出的验证页完成滑块后重试', code: result.statusCode);
          }
          // 验证通过不消耗普通网络重试次数。
          attempt--;
          continue;
        }
        if (WafSolver.isChallenge(result.body)) {
          final cookie = WafSolver.solve(result.body);
          if (cookie != null && cookie.isNotEmpty) {
            setCookie('acw_sc__v2', cookie);
            continue;
          }
          throw SiteException('站点安全校验失败，请稍后重试', code: result.statusCode);
        }
        if (result.statusCode == 403 && result.body.trim().isEmpty) {
          if (attempt < 2) {
            await Future<void>.delayed(Duration(milliseconds: 400 * (attempt + 1)));
            continue;
          }
          throw SiteException('访问被站点暂时限制，请稍后再试', code: 403);
        }
        return result;
      } on SiteException {
        rethrow;
      } on TimeoutException {
        if (attempt == 2) throw SiteException('网络连接超时，请检查网络后重试');
        await Future<void>.delayed(Duration(milliseconds: 500 * (attempt + 1)));
      } on SocketException {
        if (attempt == 2) throw SiteException('网络不可用，请检查网络连接');
        await Future<void>.delayed(Duration(milliseconds: 500 * (attempt + 1)));
      } on http.ClientException {
        if (attempt == 2) throw SiteException('网络请求失败，请稍后重试');
        await Future<void>.delayed(Duration(milliseconds: 500 * (attempt + 1)));
      }
    }
    throw SiteException('访问站点失败，请稍后重试');
  }

  Future<HttpResult> _send(
    String method,
    Uri uri, {
    Map<String, String>? form,
    HttpUpload? upload,
    String? referer,
    String? userAgent,
    Map<String, String>? headers,
  }) async {
    var currentMethod = method;
    var currentUri = uri;
    var currentForm = form;
    var currentUpload = upload;

    for (var hop = 0; hop < 6; hop++) {
      final requestHeaders = _headers(referer: referer, userAgent: userAgent, extra: headers);
      final http.BaseRequest request;
      if (currentUpload != null && currentMethod.toUpperCase() == 'POST') {
        final multipart = http.MultipartRequest(currentMethod, currentUri);
        multipart.headers.addAll(requestHeaders);
        multipart.fields.addAll(currentUpload.fields);
        // 同一个字段可以出现多次，服务端按出现顺序收，多图不会丢。
        for (final file in currentUpload.allFiles) {
          multipart.files.add(http.MultipartFile.fromBytes(
            currentUpload.field,
            file.bytes,
            filename: file.filename,
          ));
        }
        request = multipart;
      } else {
        final plain = http.Request(currentMethod, currentUri);
        plain.headers.addAll(requestHeaders);
        if (currentForm != null) {
          plain.headers['Content-Type'] = 'application/x-www-form-urlencoded';
          plain.bodyFields = currentForm;
        }
        request = plain;
      }
      request.followRedirects = false;

      // send 与读完整响应体合起来用一个总超时：分别超时会被服务端「慢速
      // 滴答」不断续命，单个请求理论上能挂很久。
      final (streamed, bytes) = await _sendOnce(request).timeout(_timeout);
      _absorbCookies(streamed.headers['set-cookie']?.split('\n') ?? const []);

      final status = streamed.statusCode;
      final location = streamed.headers['location'];
      if (status >= 300 && status < 400 && location != null && location.isNotEmpty) {
        currentUri = currentUri.resolve(location);
        if (status == 301 || status == 302 || status == 303) {
          currentMethod = 'GET';
          currentForm = null;
          currentUpload = null;
        }
        continue;
      }

      final body = _decodeBody(bytes, streamed.headers['content-encoding']);
      return HttpResult(status, body, currentUri, streamed.headers);
    }
    throw SiteException('页面跳转过于频繁');
  }

  Future<(http.StreamedResponse, List<int>)> _sendOnce(http.BaseRequest request) async {
    final streamed = await _client.send(request);
    final bytes = await streamed.stream.toBytes();
    return (streamed, bytes);
  }

  String _decodeBody(List<int> bytes, String? encoding) {
    try {
      if (bytes.length >= 2 && bytes[0] == 0x1f && bytes[1] == 0x8b) {
        return utf8.decode(gzip.decode(bytes), allowMalformed: true);
      }
      if ((encoding ?? '').toLowerCase().contains('gzip')) {
        return utf8.decode(gzip.decode(bytes), allowMalformed: true);
      }
      if ((encoding ?? '').toLowerCase().contains('deflate')) {
        return utf8.decode(zlib.decode(bytes), allowMalformed: true);
      }
    } catch (_) {
      // 压缩流损坏时退回原文。
    }
    return utf8.decode(bytes, allowMalformed: true);
  }
}
