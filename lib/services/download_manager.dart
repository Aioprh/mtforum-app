import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/app_config.dart';
import '../core/forum_link.dart';
import '../core/http_session.dart';
import '../core/waf_solver.dart';

/// 从 `Content-Disposition` 响应头解析文件名。
///
/// 同时兼容 RFC 5987 的 `filename*=UTF-8''%E9%80%97...`（中文附件名在 Discuz
/// 里基本都走这一种）和普通 `filename="xxx.txt"`。
String? filenameFromContentDisposition(String? header) {
  if (header == null || header.trim().isEmpty) return null;
  // 优先 filename*：避免同时存在 ASCII 兜底 filename 时被前者抢先匹配。
  final encoded = RegExp(
    r'''filename\*\s*=\s*([^']*)'[^']*'([^;\r\n]+)''',
    caseSensitive: false,
  ).firstMatch(header);
  if (encoded != null) {
    final raw = _stripQuotes(encoded.group(2)!.trim());
    final charset = encoded.group(1)!.trim().toLowerCase();
    try {
      if (charset == 'utf-8' || charset == 'utf8' || charset.isEmpty) {
        return _sanitizeFilename(utf8.decode(
          _percentBytes(raw),
          allowMalformed: true,
        ));
      }
    } catch (_) {
      // 解码失败退回下面的 filename。
    }
  }
  final plain = RegExp(
    r'''filename\s*=\s*("(?:[^"\\]|\\.)*"|[^;\r\n]+)''',
    caseSensitive: false,
  ).firstMatch(header);
  if (plain != null) {
    return _sanitizeFilename(_stripQuotes(plain.group(1)!.trim()));
  }
  return null;
}

/// 挑出真正可用的下载文件名。
///
/// 直接访问 `forum.php?mod=attachment&aid=…` 时 URL 最后一段是 `forum.php`，
/// 若拿它当文件名，下载完会得到一个叫 `forum.php` 的脚本而不是原始附件。
String? resolveDownloadFilename({
  String? suggestedFilename,
  String? contentDisposition,
  required Uri uri,
}) {
  final fromHeader = filenameFromContentDisposition(contentDisposition);
  if (fromHeader != null) return fromHeader;

  final fromSuggest = _usableFilename(suggestedFilename);
  if (fromSuggest != null) return fromSuggest;

  final segment = uri.pathSegments.isEmpty ? '' : uri.pathSegments.last;
  return _usableFilename(Uri.decodeComponent(segment));
}

String _stripQuotes(String value) {
  var text = value.trim();
  if (text.length >= 2 && text.startsWith('"') && text.endsWith('"')) {
    text = text.substring(1, text.length - 1).replaceAll(r'\"', '"');
  }
  return text.trim();
}

List<int> _percentBytes(String text) {
  final out = <int>[];
  for (var i = 0; i < text.length; i++) {
    if (text.codeUnitAt(i) == 0x25 && i + 2 < text.length) {
      final hex = text.substring(i + 1, i + 3);
      final value = int.tryParse(hex, radix: 16);
      if (value != null) {
        out.add(value);
        i += 2;
        continue;
      }
    }
    // 非 %XX 的字符按 latin1/ascii 直接收（UTF-8 文件名都会写成 %XX）。
    out.add(text.codeUnitAt(i) & 0xff);
  }
  return out;
}

String? _sanitizeFilename(String? raw) {
  if (raw == null) return null;
  final cleaned = raw
      .trim()
      .replaceAll('\\', '/')
      .split('/')
      .last
      .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_')
      .trim();
  if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') return null;
  return cleaned;
}

String? _usableFilename(String? candidate) {
  final clean = _sanitizeFilename(candidate);
  if (clean == null) return null;
  final lower = clean.toLowerCase();
  final dot = lower.lastIndexOf('.');
  if (dot <= 0 || dot == lower.length - 1) return null;
  final ext = lower.substring(dot);
  // .php / .html 说明拿到的只是脚本或网页地址，不是附件本体。
  if (const {'.php', '.html', '.htm', '.asp', '.aspx', '.jsp'}.contains(ext)) {
    return null;
  }
  return clean;
}

class DownloadRecord {
  const DownloadRecord({
    required this.url,
    required this.path,
    required this.name,
    required this.time,
    this.status = 'completed',
    this.receivedBytes = 0,
    this.totalBytes = -1,
    this.error = '',
  });

  final String url;
  final String path;
  final String name;
  final String time;
  final String status;
  final int receivedBytes;
  final int totalBytes;
  final String error;

  DownloadRecord copyWith({
    String? status,
    int? receivedBytes,
    int? totalBytes,
    String? error,
  }) => DownloadRecord(
        url: url,
        path: path,
        name: name,
        time: time,
        status: status ?? this.status,
        receivedBytes: receivedBytes ?? this.receivedBytes,
        totalBytes: totalBytes ?? this.totalBytes,
        error: error ?? this.error,
      );

  Map<String, dynamic> toJson() => {
        'url': url,
        'path': path,
        'name': name,
        'time': time,
        'status': status,
        'receivedBytes': receivedBytes,
        'totalBytes': totalBytes,
        'error': error,
      };

  factory DownloadRecord.fromJson(Map<String, dynamic> json) => DownloadRecord(
        url: json['url'] as String? ?? '',
        path: json['path'] as String? ?? '',
        name: json['name'] as String? ?? 'download',
        time: json['time'] as String? ?? '',
        status: json['status'] as String? ?? 'completed',
        receivedBytes: json['receivedBytes'] as int? ?? 0,
        totalBytes: json['totalBytes'] as int? ?? -1,
        error: json['error'] as String? ?? '',
      );
}

class DownloadManager extends ChangeNotifier {
  DownloadManager._();
  static final DownloadManager instance = DownloadManager._();
  static const _key = 'mt_forum_download_history_v1';
  final List<DownloadRecord> records = [];
  bool initialized = false;

  Future<void> load() async {
    if (initialized) return;
    final prefs = await SharedPreferences.getInstance();
    final values = prefs.getStringList(_key) ?? const <String>[];
    records
      ..clear()
      ..addAll(values.map((value) {
        try {
          final record = DownloadRecord.fromJson(jsonDecode(value) as Map<String, dynamic>);
          // A process killed mid-download cannot resume this HTTP stream; make that explicit.
          return record.status == 'downloading'
              ? record.copyWith(status: 'interrupted', error: '应用关闭时下载中断，可重新下载')
              : record;
        } catch (_) {
          return null;
        }
      }).whereType<DownloadRecord>());
    initialized = true;
    notifyListeners();
    await _save();
  }

  Future<DownloadRecord> download(
    String rawUrl, {
    void Function(int received, int total)? onProgress,
    Map<String, String>? headers,
    String? suggestedFilename,
  }) async {
    await load();
    final uri = Uri.tryParse(rawUrl);
    if (uri == null || !{'http', 'https'}.contains(uri.scheme)) {
      throw const HttpException('不支持的下载地址');
    }
    final directory = await getApplicationDocumentsDirectory();
    final folder = Directory('${directory.path}/downloads');
    await folder.create(recursive: true);

    final session = HttpSession.instance;
    final forumHost = Uri.parse(AppConfig.base).host;
    // 合并会话 Cookie 和调用方（如 WebView）传来的 Cookie，而不是二选一：
    // WebView 往往只有部分 Cookie，丢掉 HttpSession 的登录凭证就会被判成游客。
    final cookieMap = <String, String>{};
    if (uri.host == forumHost || uri.host.endsWith('.$forumHost')) {
      _parseCookiePairs(session.cookieHeader).forEach((k, v) => cookieMap[k] = v);
    }
    final headerMap = <String, String>{...?headers};
    headerMap.removeWhere((key, value) {
      if (key.toLowerCase() != 'cookie') return false;
      _parseCookiePairs(value).forEach((k, v) => cookieMap[k] = v);
      return true;
    });

    final client = HttpClient();
    var targetPath = '';
    DownloadRecord? record;
    var lastPersist = DateTime.now();
    try {
      final response = await _openResponse(
        client,
        uri,
        headerMap: headerMap,
        cookieMap: cookieMap,
        forumHost: forumHost,
      );

      // 响应头已到手，再决定文件名：Content-Disposition 里的名字比 URL 最后一段准。
      final contentDisposition =
          response.streamResponse.headers.value('content-disposition');
      var name = resolveDownloadFilename(
            suggestedFilename: suggestedFilename,
            contentDisposition: contentDisposition,
            uri: response.uri,
          ) ??
          'download_${DateTime.now().millisecondsSinceEpoch}';
      name = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
      var target = '${folder.path}/$name';
      if (await File(target).exists() ||
          records.any((item) => item.path == target && item.status == 'downloading')) {
        final dot = name.lastIndexOf('.');
        final base = dot > 0 ? name.substring(0, dot) : name;
        final ext = dot > 0 ? name.substring(dot) : '';
        name = '${base}_${DateTime.now().millisecondsSinceEpoch}$ext';
        target = '${folder.path}/$name';
      }
      targetPath = target;

      record = DownloadRecord(
        url: response.uri.toString(),
        path: target,
        name: name,
        time: DateTime.now().toIso8601String(),
        status: 'downloading',
        totalBytes: response.contentLength,
      );
      records.insert(0, record);
      notifyListeners();
      await _save();

      final sink = File(target).openWrite();
      var received = 0;
      try {
        sink.add(response.initialBytes);
        received += response.initialBytes.length;
        onProgress?.call(received, response.contentLength);
        final iterator = response.iterator;
        while (await iterator.moveNext()) {
          final chunk = iterator.current;
          sink.add(chunk);
          received += chunk.length;
          onProgress?.call(received, response.contentLength);
          record = record!.copyWith(receivedBytes: received, totalBytes: response.contentLength);
          _replaceRecord(record);
          if (DateTime.now().difference(lastPersist).inMilliseconds >= 600) {
            lastPersist = DateTime.now();
            await _save();
          }
        }
      } finally {
        await sink.close();
      }
      final completed = record!.copyWith(
        status: 'completed',
        receivedBytes: received,
        totalBytes: response.contentLength > 0 ? response.contentLength : received,
        error: '',
      );
      _replaceRecord(completed);
      await _save();
      return completed;
    } catch (e) {
      if (targetPath.isNotEmpty) {
        final partial = File(targetPath);
        if (await partial.exists()) await partial.delete();
      }
      final message = e is HttpException ? e.message : e.toString();
      if (record != null) {
        final failed = record.copyWith(status: 'failed', error: message);
        _replaceRecord(failed);
        await _save();
      }
      if (e is HttpException) rethrow;
      throw HttpException(message);
    } finally {
      client.close(force: true);
    }
  }

  Map<String, String> _parseCookiePairs(String header) {
    final result = <String, String>{};
    for (final part in header.split(';')) {
      final eq = part.indexOf('=');
      if (eq <= 0) continue;
      final key = part.substring(0, eq).trim();
      final value = part.substring(eq + 1).trim();
      if (key.isNotEmpty) result[key] = value;
    }
    return result;
  }

  /// 手动跟随重定向并处理 `acw_sc__v2` 安全校验。
  ///
  /// `HttpClient` 自动跳转时跨 302 丢 Cookie 的情况时有发生，且原生下载器
  /// 不经过 `HttpSession`，遇到 WAF 挑战页必须自己解一次再重发。
  Future<_DownloadResponse> _openResponse(
    HttpClient client,
    Uri initialUri, {
    required Map<String, String> headerMap,
    required Map<String, String> cookieMap,
    required String forumHost,
  }) async {
    var currentUri = initialUri;
    var wafRetries = 0;
    var htmlRedirects = 0;
    var captchaRetries = 0;
    for (var attempt = 0; attempt < 10; attempt++) {
      final request = await client.getUrl(currentUri);
      request.followRedirects = false;
      final userAgent = headerMap.entries
          .firstWhere((e) => e.key.toLowerCase() == 'user-agent', orElse: () => const MapEntry('', ''))
          .value;
      request.headers.set(
        HttpHeaders.userAgentHeader,
        userAgent.isNotEmpty ? userAgent : AppConfig.userAgent,
      );
      final referer = headerMap.entries
          .firstWhere((e) => e.key.toLowerCase() == 'referer', orElse: () => const MapEntry('', ''))
          .value;
      request.headers.set(HttpHeaders.refererHeader, referer.isNotEmpty ? referer : AppConfig.base);
      headerMap.forEach((key, value) {
        final lower = key.toLowerCase();
        if (lower != 'user-agent' && lower != 'referer' && lower != 'cookie' && lower != 'host') {
          request.headers.set(key, value);
        }
      });
      final isSameOrigin = currentUri.host == initialUri.host;
      if (isSameOrigin && cookieMap.isNotEmpty) {
        request.headers.set(
          HttpHeaders.cookieHeader,
          cookieMap.entries.map((e) => '${e.key}=${e.value}').join('; '),
        );
      }

      final response = await request.close();
      _absorbResponseCookies(response, cookieMap, forumHost);

      if (const {301, 302, 303, 307, 308}.contains(response.statusCode)) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        await response.drain<void>();
        if (location == null || location.trim().isEmpty) {
          throw HttpException('下载重定向缺少目标地址', uri: currentUri);
        }
        currentUri = currentUri.resolve(location.trim());
        continue;
      }

      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.drain<void>();
        throw HttpException('下载失败：HTTP ${response.statusCode}', uri: currentUri);
      }

      // 先读前 4KB 嗅探：若是 WAF 挑战页就解 Cookie 重试，若是 HTML 网页
      // （未登录、无权限、积分不足）则提取提示文案报错，绝不写成附件文件。
      final initial = BytesBuilder(copy: false);
      final iterator = StreamIterator<List<int>>(response);
      try {
        while (initial.length < 4096 && await iterator.moveNext()) {
          initial.add(iterator.current);
        }
        final headBytes = initial.toBytes();
        final contentType = response.headers.contentType?.mimeType.toLowerCase() ?? '';
        final headText = utf8.decode(headBytes, allowMalformed: true);
        final trimmed = headText.trimLeft().toLowerCase();
        final looksHtml = contentType.contains('text/html') ||
            contentType.contains('application/xhtml') ||
            trimmed.startsWith('<!doctype html') ||
            trimmed.startsWith('<html') ||
            trimmed.startsWith('<head');

        if (WafSolver.isChallenge(headText)) {
          await iterator.cancel();
          final solved = WafSolver.solve(headText);
          if (solved != null && solved.isNotEmpty && wafRetries < 2) {
            wafRetries++;
            cookieMap['acw_sc__v2'] = solved;
            HttpSession.instance.setCookie('acw_sc__v2', solved);
            continue;
          }
          throw HttpException('下载被站点安全校验拦截，请稍后重试', uri: currentUri);
        }

        if (looksHtml) {
          while (initial.length < 256 * 1024 && await iterator.moveNext()) {
            initial.add(iterator.current);
          }
          await iterator.cancel();
          final html = utf8.decode(initial.toBytes(), allowMalformed: true);
          // 站点升级为阿里云 ESA 滑块验证后，未放行的请求会拿到交互式验证页；
          // 弹 WebView 让用户滑一下，把放行 Cookie 同步回会话后重试原地址。
          if (WafSolver.isInteractiveChallenge(html)) {
            if (captchaRetries >= 2) {
              throw HttpException('站点安全验证未通过，请稍后重试', uri: currentUri);
            }
            if (captchaRetries > 0) {
              HttpSession.instance.onVerificationIneffective?.call();
            }
            captchaRetries++;
            final passed = await HttpSession.instance.completeVerification();
            if (!passed) {
              throw HttpException('站点要求完成安全验证，请先通过滑块验证后重试', uri: currentUri);
            }
            if (isSameOrigin) {
              _parseCookiePairs(HttpSession.instance.cookieHeader)
                  .forEach((key, value) => cookieMap[key] = value);
            }
            continue;
          }
          // Discuz 扣积分附件：先 302 到 misc&action=attachcredit 的「提示信息」
          // 跳转页（此时服务端已扣积分），页面里带 ck 签名的链接才是真正的附件
          // 地址，必须顺着跳过去，不能把跳转页当成失败提示。
          if (htmlRedirects < 5) {
            final next = _findHtmlDownloadRedirect(html, currentUri);
            if (next != null && next.toString() != currentUri.toString()) {
              htmlRedirects++;
              currentUri = next;
              continue;
            }
          }
          final message = _extractHtmlMessage(html);
          throw HttpException(message, uri: currentUri);
        }

        return _DownloadResponse(response, currentUri, headBytes, iterator);
      } catch (e) {
        await iterator.cancel();
        rethrow;
      }
    }
    throw HttpException('下载重定向次数过多', uri: currentUri);
  }

  void _absorbResponseCookies(
    HttpClientResponse response,
    Map<String, String> cookieMap,
    String forumHost,
  ) {
    for (final header in response.headers['set-cookie'] ?? const <String>[]) {
      final match = RegExp(r'^\s*([A-Za-z0-9_\-]+)=([^;]*)').firstMatch(header);
      if (match == null) continue;
      final name = match.group(1)!;
      final value = match.group(2)!;
      if (value.isEmpty || value == 'deleted') {
        cookieMap.remove(name);
      } else {
        cookieMap[name] = value;
      }
      if (value.isNotEmpty && value != 'deleted') {
        HttpSession.instance.setCookie(name, value);
      }
    }
  }

  /// 从 Discuz 的「提示信息」跳转页里找出真正的附件下载地址。
  ///
  /// 扣积分附件会先跳到 `misc&action=attachcredit` 页面，页面里既有带 `ck`
  /// 签名的 `<a href="forum.php?mod=attachment...">` 链接，也可能用 JS 或
  /// meta refresh 跳转，这里都兼容。
  Uri? _findHtmlDownloadRedirect(String html, Uri currentUri) {
    final candidates = <String>[];
    for (final match in RegExp(
      r'''<a\b[^>]*\bhref\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))''',
      caseSensitive: false,
    ).allMatches(html)) {
      candidates.add(match.group(1) ?? match.group(2) ?? match.group(3) ?? '');
    }
    for (final pattern in <RegExp>[
      RegExp(r'''(?:window\.)?location\.href\s*=\s*\\?['"]([^'"\\]+)''', caseSensitive: false),
      RegExp(r'''location\.(?:replace|assign)\(\s*\\?['"]([^'"\\]+)''', caseSensitive: false),
      RegExp(
        r'''<meta[^>]+http-equiv\s*=\s*["']?refresh["']?[^>]*content\s*=\s*["'][^"']*url\s*=\s*([^"'\s>]+)''',
        caseSensitive: false,
      ),
    ]) {
      for (final match in pattern.allMatches(html)) {
        candidates.add(match.group(1) ?? '');
      }
    }
    for (final raw in candidates) {
      final href = _decodeHtmlEntities(raw).trim();
      if (href.isEmpty || href.startsWith('#') || href.toLowerCase().startsWith('javascript:')) {
        continue;
      }
      final uri = currentUri.resolve(href);
      if (!isAttachmentDownloadUrl(uri.toString())) continue;
      if (uri.toString() == currentUri.toString()) continue;
      return uri;
    }
    return null;
  }

  /// 解码常见的 HTML 实体（含数字实体），用于提取跳转链接和错误文案。
  static String _decodeHtmlEntities(String input) {
    if (!input.contains('&')) return input;
    final named = input
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'");
    return named
        .replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
          final code = int.tryParse(m.group(1)!, radix: 16);
          return code == null ? m.group(0)! : String.fromCharCode(code);
        })
        .replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
          final code = int.tryParse(m.group(1)!);
          return code == null ? m.group(0)! : String.fromCharCode(code);
        });
  }

  /// 从下载失败返回的 HTML 提示页里挑出一句能看懂的原因。
  static String _extractHtmlMessage(String html) {
    String clean(String source) => _decodeHtmlEntities(source
            .replaceAll(RegExp(r'<script[\s\S]*?</script>', caseSensitive: false), ' ')
            .replaceAll(RegExp(r'<style[\s\S]*?</style>', caseSensitive: false), ' ')
            .replaceAll(RegExp(r'<[^>]+>'), ' '))
        // 模板加载占位、控制字符和防采集插件塞的私用区乱码不进入错误提示。
        .replaceAll(RegExp(r'[\u0000-\u0008\u000b-\u001f\u007f\u061c\u200e\u200f\u202a-\u202e\ue000-\uf8ff]'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    // 优先取 Discuz 提示框正文，避免把页面标题、「数据加载中」占位和用户信息栏
    // 一起塞进错误提示里。
    String? box;
    final boxMatch = RegExp(
      r'''<(?:div|p|dt)\b[^>]*(?:id\s*=\s*["']messagetext["']|class\s*=\s*["'][^"']*(?:jump_c|alert_info|alert_error)[^"']*["'])[^>]*>([\s\S]*?)</(?:div|p|dt)>''',
      caseSensitive: false,
    ).firstMatch(html);
    if (boxMatch != null) {
      final text = clean(boxMatch.group(1)!);
      if (text.isNotEmpty) box = text;
    }
    final cleaned = box ?? clean(html);
    final match = RegExp(
      r'(您需要登录[^。]{0,40}|请先登录[^。]{0,40}|没有权限[^。]{0,40}|无权[^。]{0,40}|积分不足[^。]{0,40}|金币不足[^。]{0,40}|附件不存在[^。]{0,40}|请不要从外部链接[^。]{0,40}|抱歉[，,]?[^。]{0,60})',
    ).firstMatch(cleaned);
    final reason = match?.group(0) ?? (cleaned.length > 60 ? cleaned.substring(0, 60) : cleaned);
    if (reason.isEmpty) {
      return '站点返回了网页而不是附件（可能需要登录、回复解锁或积分不足）';
    }
    return '无法下载附件：$reason';
  }

  void _replaceRecord(DownloadRecord updated) {
    final index = records.indexWhere((record) => record.path == updated.path);
    if (index >= 0) records[index] = updated;
    notifyListeners();
  }

  Future<void> remove(DownloadRecord record, {bool deleteFile = false}) async {
    records.removeWhere((item) => item.path == record.path);
    if (deleteFile) {
      final file = File(record.path);
      if (await file.exists()) await file.delete();
    }
    notifyListeners();
    await _save();
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_key, records.map((record) => jsonEncode(record.toJson())).toList());
  }
}

class _DownloadResponse {
  const _DownloadResponse(this.streamResponse, this.uri, this.initialBytes, this.iterator);

  final HttpClientResponse streamResponse;
  final Uri uri;

  /// 嗅探阶段已经读出的前若干字节。
  final List<int> initialBytes;

  /// 指向剩余正文的迭代器。
  final StreamIterator<List<int>> iterator;

  int get contentLength => streamResponse.contentLength;
}
