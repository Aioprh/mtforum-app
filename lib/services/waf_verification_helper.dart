import 'dart:convert';

import 'package:in_app_webview_flutter/flutter_inappwebview.dart';

import '../core/app_config.dart';
import '../core/http_session.dart';
import '../core/native_bridge.dart';

/// 滑块控件当前的位置和可拖动行程（CSS 像素）。
class WafSliderGeometry {
  const WafSliderGeometry({
    required this.isCaptcha,
    required this.sliderReady,
    required this.centerX,
    required this.centerY,
    required this.travel,
    required this.dpr,
  });

  final bool isCaptcha;
  final bool sliderReady;
  final double centerX;
  final double centerY;
  final double travel;
  final double dpr;
}

/// 阿里云 ESA 验证页的页面状态探测脚本：返回 JSON 字符串，便于跨插件解析。
const String kWafPageStateJs = '''
(function () {
  var url = location.href;
  var s = document.querySelector('#aliyunCaptcha-sliding-slider');
  if (!s) {
    var hasRender = !!document.getElementById('renderData') || document.title === '滑动验证页面';
    return JSON.stringify({
      url: url,
      captcha: hasRender,
      sliderReady: false,
      left: 0,
      width: 0
    });
  }
  var body = s.parentElement;
  var sr = s.getBoundingClientRect();
  var br = body ? body.getBoundingClientRect() : null;
  var trackW = (br && br.width > sr.width) ? br.width : sr.width * 8;
  var left = parseFloat(window.getComputedStyle(s).left);
  if (!isFinite(left)) left = 0;
  return JSON.stringify({
    url: url,
    captcha: true,
    sliderReady: sr.width > 0 && sr.height > 0 && left < 5,
    x: sr.left + sr.width / 2,
    y: sr.top + sr.height / 2,
    dist: Math.max(40, trackW - sr.width - 1),
    dpr: window.devicePixelRatio || 1,
    left: left,
    width: sr.width
  });
})()
''';

/// 解析 [kWafPageStateJs] 的返回值；页面还没加载好时返回 null。
WafSliderGeometry? parseWafPageState(dynamic raw, {required bool readyStateOk}) {
  Map<String, dynamic>? map;
  if (raw is String && raw.isNotEmpty) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) map = decoded;
    } catch (_) {
      return null;
    }
  } else if (raw is Map) {
    map = raw.map((key, value) => MapEntry('$key', value));
  }
  if (map == null) return null;
  final url = '${map['url'] ?? ''}';
  if (url.isEmpty || url == 'about:blank') return null;
  final isCaptcha = map['captcha'] == true;
  final x = (map['x'] as num?)?.toDouble() ?? 0;
  final y = (map['y'] as num?)?.toDouble() ?? 0;
  final dist = (map['dist'] as num?)?.toDouble() ?? 0;
  final dpr = (map['dpr'] as num?)?.toDouble() ?? 1;
  return WafSliderGeometry(
    isCaptcha: isCaptcha,
    sliderReady: readyStateOk && isCaptcha && map['sliderReady'] == true && dist >= 40 && x > 0 && y > 0,
    centerX: x,
    centerY: y,
    travel: dist,
    dpr: dpr > 0 ? dpr : 1,
  );
}

/// 给验证入口 URL 追加一个唯一标记参数，供原生层在视图树里精确找到这个 WebView。
///
/// Discuz 和 ESA 都会保留未知 query 参数并原样带回跳转页。
String buildVerificationUrl(String baseUrl, String markerParam, String token) {
  final uri = Uri.parse(baseUrl);
  final params = Map<String, String>.of(uri.queryParameters)..[markerParam] = token;
  return uri.replace(queryParameters: params).toString();
}

/// 把原生会话里的 Cookie 同步进 WebView（避免验证时掉登录态）。
Future<void> syncSessionCookiesToWebView() async {
  final raw = HttpSession.instance.cookieHeader;
  if (raw.isEmpty) return;
  final manager = CookieManager.instance();
  for (final part in raw.split(';')) {
    final eq = part.indexOf('=');
    if (eq <= 0) continue;
    final name = part.substring(0, eq).trim();
    final value = part.substring(eq + 1).trim();
    if (name.isEmpty || value.isEmpty) continue;
    try {
      await manager.setCookie(
        url: WebUri(AppConfig.base),
        name: name,
        value: value,
        path: '/',
      ).timeout(const Duration(milliseconds: 800));
    } catch (_) {
      // 单个 Cookie 写失败或超时不阻塞其余。
    }
  }
}

/// 把 WebView 里的全部论坛相关 Cookie（含 `.binmt.cc` 域 Cookie 和放行 Cookie）收回原生会话。
Future<int> harvestWebViewCookiesToSession() async {
  final manager = CookieManager.instance();
  final merged = <String, String>{};
  try {
    final list = await manager
        .getCookies(url: WebUri(AppConfig.base))
        .timeout(const Duration(seconds: 2));
    for (final c in list) {
      if (c.name.isNotEmpty) merged[c.name] = '${c.value ?? ''}';
    }
  } catch (_) {}
  try {
    final all = await manager.getAllCookies().timeout(const Duration(seconds: 1));
    for (final c in all) {
      final domain = c.domain ?? '';
      if (c.name.isNotEmpty && domain.contains('binmt.cc')) {
        merged[c.name] = '${c.value ?? ''}';
      }
    }
  } catch (_) {}
  var count = 0;
  for (final entry in merged.entries) {
    if (entry.value.isEmpty) continue;
    HttpSession.instance.setCookie(entry.key, entry.value);
    count++;
  }
  // 不要调用 manager.flush()：插件安卓侧 MyCookieManager.flush 没有回调
  // MethodChannel.Result，Dart 的 await 会永久挂起，导致整个请求卡死。
  return count;
}

/// 尝试一次原生手势自动拖滑块；返回是否成功派发了手势。
Future<bool> tryAutoDragOnce(InAppWebViewController? controller, String marker) async {
  if (controller == null) return false;
  try {
    final raw = await controller
        .evaluateJavascript(source: kWafPageStateJs)
        .timeout(const Duration(seconds: 2));
    final state = parseWafPageState(raw, readyStateOk: true);
    if (state == null || !state.sliderReady) return false;
    return await NativeBridge.dragWebViewSlider(
      marker: marker,
      startX: state.centerX,
      startY: state.centerY,
      distance: state.travel,
      scale: state.dpr,
    ).timeout(const Duration(seconds: 6));
  } catch (_) {
    return false;
  }
}
