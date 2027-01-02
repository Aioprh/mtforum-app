import 'package:flutter/services.dart';

/// 原生能力桥：系统分享、图片保存到相册。
class NativeBridge {
  const NativeBridge._();

  static const MethodChannel _channel = MethodChannel('cc.binmt.mt_forum/native');

  /// 向带有 [marker] 标识的 WebView 注入原生触摸事件自动拖动滑块。
  ///
  /// 原生 MotionEvent 在 WebView 内触发 `isTrusted=true` 的触摸事件，绕过
  /// 验证码对 JS 合成事件（`isTrusted=false`）的拦截。仅在 Android 上实现。
  static Future<bool> dragWebViewSlider({
    required String marker,
    required double startX,
    required double startY,
    required double distance,
    required double scale,
  }) async {
    try {
      return await _channel.invokeMethod<bool>('dragWebViewSlider', {
            'marker': marker,
            'startX': startX,
            'startY': startY,
            'distance': distance,
            'scale': scale,
          }).timeout(const Duration(seconds: 6)) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// 本机首选 ABI，例如 `arm64-v8a`；取不到返回空串。
  static Future<String> supportedAbi() async {
    try {
      return await _channel.invokeMethod<String>('supportedAbi') ?? '';
    } catch (_) {
      return '';
    }
  }

  /// 把下载好的 APK 交给系统安装器。
  ///
  /// 复用 `openDownloadedFile`：原生那边已经按扩展名把 apk 单独走了
  /// ACTION_VIEW（直接开安装器，不弹「用什么打开」）。
  static Future<bool> installApk(String path, {String name = ''}) async {
    try {
      return await _channel.invokeMethod<bool>('openDownloadedFile', {
        'path': path,
        'name': name.isEmpty ? path.split('/').last : name,
      }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// 用系统应用打开一个已下载的文件；成功返回 null，失败返回原因文案。
  static Future<String?> openDownloadedFile(String path, {String name = ''}) async {
    try {
      final ok = await _channel.invokeMethod<bool>('openDownloadedFile', {
        'path': path,
        'name': name.isEmpty ? path.split('/').last : name,
      });
      return ok == true ? null : '打开失败';
    } on PlatformException catch (e) {
      return e.message ?? '没有找到可打开此文件的应用';
    } catch (e) {
      return '打开失败：$e';
    }
  }

  static Future<bool> shareText(String text) async {
    try {
      await _channel.invokeMethod<bool>('shareText', {'text': text});
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> saveImage(Uint8List bytes, {String name = 'mt_forum.jpg'}) async {
    try {
      final ok = await _channel.invokeMethod<bool>('saveImage', {
        'bytes': bytes,
        'name': name,
      });
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }
}
