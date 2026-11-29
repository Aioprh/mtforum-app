import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 系统通知的原生桥。
///
/// Android 侧负责弹通知、开通知渠道、起消息检测的前台服务；这里只做薄封装。
/// 点击通知的跳转目标用 JSON 字符串透传，由界面层解析（见 [taps]）。
class MessageNotifier {
  const MessageNotifier._();

  static const MethodChannel _channel = MethodChannel('cc.binmt.mt_forum/native');

  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static final StreamController<String> _taps =
      StreamController<String>.broadcast();

  /// 点通知的事件流，参数是原生透传的路由串（热启动时触发）。
  static Stream<String> get taps => _taps.stream;

  static bool _bound = false;

  /// 挂上原生回调。重复调用无副作用。
  static void bind() {
    if (_bound || !supported) return;
    _bound = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'onNotificationTap') return null;
      final route = (call.arguments as String?)?.trim() ?? '';
      if (route.isNotEmpty) _taps.add(route);
      return null;
    });
  }

  /// App 被通知拉起时，启动 Intent 里带着的路由。取一次就清掉。
  static Future<String?> consumeLaunchRoute() async {
    if (!supported) return null;
    try {
      final value = await _channel.invokeMethod<String>('consumeNotificationRoute');
      final route = value?.trim() ?? '';
      return route.isEmpty ? null : route;
    } catch (_) {
      return null;
    }
  }

  /// 系统此刻是否允许弹通知（含 Android 13 的运行时权限与渠道开关）。
  static Future<bool> canPost() async {
    if (!supported) return false;
    try {
      return await _channel.invokeMethod<bool>('messageNotificationPermission') ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// 申请通知权限；已授权直接返回 true。
  static Future<bool> requestPermission() async {
    if (!supported) return false;
    try {
      return await _channel.invokeMethod<bool>('requestNotificationPermission') ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// 打开系统的应用通知设置页。Android 13 起拒绝过一次后，系统不会再弹
  /// 授权框，只能让用户自己去设置里打开。
  static Future<void> openSettings() async {
    if (!supported) return;
    try {
      await _channel.invokeMethod<void>('openNotificationSettings');
    } catch (_) {
      // 系统页面拉不起来时保持原样。
    }
  }

  static Future<bool> show({
    required int id,
    required String title,
    required String body,
    required String route,
  }) async {
    if (!supported) return false;
    try {
      return await _channel.invokeMethod<bool>('showMessageNotification', {
            'id': id,
            'title': title,
            'body': body,
            'route': route,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> cancel(int id) async {
    if (!supported) return;
    try {
      await _channel.invokeMethod<void>(
        'cancelMessageNotification',
        {'id': id},
      );
    } catch (_) {
      // 通知已经被用户划掉时取消会失败，不影响主流程。
    }
  }

  static Future<void> cancelAll() async {
    if (!supported) return;
    try {
      await _channel.invokeMethod<void>('cancelAllMessageNotifications');
    } catch (_) {
      // 同上。
    }
  }

  /// 起一个前台服务把进程按住，让后台的定时检测还能跑。
  static Future<bool> startWatch() async {
    if (!supported) return false;
    try {
      return await _channel.invokeMethod<bool>('startMessageWatch') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> stopWatch() async {
    if (!supported) return;
    try {
      await _channel.invokeMethod<void>('stopMessageWatch');
    } catch (_) {
      // 服务没起来时停止也会失败，忽略。
    }
  }

  static Future<bool> watchRunning() async {
    if (!supported) return false;
    try {
      return await _channel.invokeMethod<bool>('messageWatchRunning') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 拉起系统的「忽略电池优化」确认框；部分 ROM 会退到设置列表。
  static Future<void> requestIgnoreBatteryOptimizations() async {
    if (!supported) return;
    try {
      await _channel.invokeMethod<void>('requestIgnoreBatteryOptimizations');
    } catch (_) {
      // 系统页面拉不起来不影响主流程。
    }
  }
}
