import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/models.dart';
import '../state/app_state.dart';
import 'message_notifier.dart';

/// 一条待弹出的系统通知。
@immutable
class WatchNotice {
  const WatchNotice({
    required this.id,
    required this.title,
    required this.body,
    required this.route,
  });

  final int id;
  final String title;
  final String body;

  /// 点通知要打开哪里，JSON 字符串，见 [MessageWatch.decodeRoute]。
  final String route;
}

/// 一次比对的产物：要弹的通知 + 下次比对用的快照 + 当前未读数。
class WatchDiff {
  const WatchDiff({
    required this.notices,
    required this.seenPm,
    required this.seenNoticeUnread,
    required this.unread,
  });

  final List<WatchNotice> notices;
  final Map<int, String> seenPm;
  final int seenNoticeUnread;
  final int unread;
}

/// 比对「上次看到的」与「这次拉到的」，产出新通知。
///
/// [primed] 为 false 时是首次建基线：只记录快照，不弹通知，避免一开开关
/// 就把历史未读全部轰炸一遍。
///
/// 私信按会话为粒度：只有未读会话参与快照，摘要（preview）变化才算新消息，
/// 用户读完后该会话从快照移除，对方再发就会重新提醒。
///
/// 提醒只比总数：站点的提醒总览页把各分类未读数写在导航红点里，一次请求
/// 拿得到；逐条列表要按分类各打一页，后台每五分钟跑一次太贵。
WatchDiff diffWatchState({
  required Map<int, String> seenPm,
  required List<PmConversation> conversations,
  required int noticeUnread,
  required int seenNoticeUnread,
  bool primed = true,
}) {
  final nextPm = <int, String>{};
  final produced = <WatchNotice>[];

  for (final conversation in conversations) {
    if (!conversation.unread) continue;
    nextPm[conversation.uid] = conversation.preview;
    if (!primed) continue;
    if (seenPm[conversation.uid] == conversation.preview) continue;
    final name = conversation.name.isEmpty ? '坛友' : conversation.name;
    final preview = _oneLine(conversation.preview);
    produced.add(
      WatchNotice(
        id: 100000 + conversation.uid,
        title: '$name 发来私信',
        body: preview.isEmpty ? '点击查看私信' : preview,
        route: jsonEncode({
          'type': 'pm',
          'uid': conversation.uid,
          'name': conversation.name,
        }),
      ),
    );
  }

  if (primed && noticeUnread > seenNoticeUnread) {
    final fresh = noticeUnread - seenNoticeUnread;
    produced.add(
      WatchNotice(
        id: 990001,
        title: '收到 $fresh 条新提醒',
        body: '有人回复了你的帖子或提到了你，点击查看',
        route: jsonEncode({'type': 'notices'}),
      ),
    );
  }

  return WatchDiff(
    notices: produced,
    seenPm: nextPm,
    seenNoticeUnread: noticeUnread,
    unread: nextPm.length + noticeUnread,
  );
}

String _oneLine(String value) {
  final line = value.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (line.length <= 80) return line;
  return '${line.substring(0, 79)}…';
}

/// 私信 / 提醒的后台检测与通知调度。
///
/// 只在用户主动开启后工作：拉起前台服务保活，定时调论坛接口比对未读，
/// 发现新内容就弹系统通知。所有网络请求复用 [AppState] 里那套登录态与
/// 解析逻辑，不额外维护一份 Cookie。
class MessageWatch extends ChangeNotifier {
  MessageWatch._();

  static final MessageWatch instance = MessageWatch._();

  static const String _enabledKey = 'mt_forum_message_notify';

  /// 后台检测间隔。论坛不是即时通讯，五分钟一次足够，也不至于明显耗电。
  static const Duration interval = Duration(minutes: 5);

  /// 从后台切回来 / 手动检测的最小间隔，避免来回切应用就打满请求。
  static const Duration minGap = Duration(seconds: 60);

  bool _enabled = false;
  bool _running = false;
  int _unread = 0;
  bool _polling = false;
  bool _primed = false;
  DateTime? _lastCheckedAt;
  String? _lastError;

  Map<int, String> _seenPm = <int, String>{};
  int _seenNoticeUnread = 0;

  /// 最近一次拉到的会话列表。请求失败时沿用，避免把角标误清零。
  List<PmConversation> _lastPm = const <PmConversation>[];
  int _noticeUnread = 0;

  Timer? _timer;
  SharedPreferences? _prefs;
  bool _lastLoggedIn = false;

  bool get enabled => _enabled;

  /// 前台保活服务此刻是否在跑；关掉时恒为 false。
  bool get running => _running;

  /// 未读私信会话 + 未读提醒的合计，给首页角标用。
  int get unread => _unread;

  DateTime? get lastCheckedAt => _lastCheckedAt;

  String? get lastError => _lastError;

  Future<void> load() async {
    MessageNotifier.bind();
    _prefs ??= await SharedPreferences.getInstance();
    _enabled = _prefs!.getBool(_enabledKey) ?? false;
    _lastLoggedIn = AppState.instance.isLoggedIn;
    AppState.instance.addListener(_onAppStateChanged);
    if (_enabled) unawaited(start());
  }

  /// 登录态变了要跟着起停：之前开着开关但没登录时，登录成功要自动恢复；
  /// 退出登录则把后台检测收掉，别拿失效 Cookie 一直打站点。
  void _onAppStateChanged() {
    final loggedIn = AppState.instance.isLoggedIn;
    if (loggedIn == _lastLoggedIn) return;
    _lastLoggedIn = loggedIn;
    if (loggedIn && _enabled && !_running) {
      unawaited(start());
    } else if (!loggedIn && (_timer != null || _running)) {
      unawaited(stop());
    }
  }

  /// 开关。打开时申请通知权限并拉起前台服务；被拒绝返回 false。
  Future<bool> setEnabled(bool value) async {
    _prefs ??= await SharedPreferences.getInstance();
    if (!value) {
      _enabled = false;
      await _prefs!.setBool(_enabledKey, false);
      await stop();
      notifyListeners();
      return true;
    }

    if (!AppState.instance.isLoggedIn) {
      _lastError = '请先登录';
      notifyListeners();
      return false;
    }
    final granted = await MessageNotifier.requestPermission();
    if (!granted) {
      _lastError = '系统通知权限未授予';
      notifyListeners();
      return false;
    }
    _enabled = true;
    _lastError = null;
    await _prefs!.setBool(_enabledKey, true);
    await start();
    notifyListeners();
    return true;
  }

  Future<void> start() async {
    if (!MessageNotifier.supported) {
      _lastError = '当前平台不支持系统通知';
      notifyListeners();
      return;
    }
    if (!AppState.instance.isLoggedIn) {
      _lastError = '登录后才会检测新消息';
      notifyListeners();
      return;
    }
    MessageNotifier.bind();
    _running = await MessageNotifier.startWatch();
    _timer?.cancel();
    _timer = Timer.periodic(interval, (_) => unawaited(checkNow()));
    notifyListeners();
    // 首屏还在加载帖子，先让一让带宽；这次只建基线，不弹旧消息。
    unawaited(
      Future<void>.delayed(const Duration(seconds: 4), () async {
        if (_enabled) await checkNow(force: true);
      }),
    );
  }

  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    await MessageNotifier.stopWatch();
    _running = false;
    _primed = false;
    _seenPm = <int, String>{};
    _seenNoticeUnread = 0;
    _noticeUnread = 0;
    _lastPm = const <PmConversation>[];
    _unread = 0;
    notifyListeners();
  }

  /// 回到前台时对齐一次：服务被系统收掉了就重新拉起，顺手查一遍。
  Future<void> sync() async {
    if (!_enabled) return;
    if (!AppState.instance.isLoggedIn) return;
    if (!MessageNotifier.supported) return;
    final alive = await MessageNotifier.watchRunning();
    if (!alive) {
      _running = await MessageNotifier.startWatch();
      notifyListeners();
    }
    await checkNow();
  }

  /// 立即检测。`force` 绕过 [minGap] 与开关检查（首次建基线、手动点击时用）。
  Future<void> checkNow({bool force = false}) async {
    if (_polling) return;
    if (!_enabled && !force) return;
    if (!AppState.instance.isLoggedIn) return;
    final last = _lastCheckedAt;
    if (!force && last != null && DateTime.now().difference(last) < minGap) {
      return;
    }
    _polling = true;
    var pmOk = false;
    var noticeOk = false;
    try {
      final repo = AppState.instance.repo;
      try {
        _lastPm = await repo.fetchPmConversations();
        pmOk = true;
      } catch (_) {
        // 单边失败时沿用上一次的会话列表，别把未读角标误清零。
      }
      try {
        _noticeUnread = await repo.fetchNoticeUnreadCount();
        noticeOk = true;
      } catch (_) {
        // 同上：保留旧的提醒计数。
      }
      if (!pmOk && !noticeOk) {
        _lastError = '检测失败，请检查网络或登录状态';
        return;
      }

      final diff = diffWatchState(
        seenPm: _seenPm,
        conversations: _lastPm,
        noticeUnread: _noticeUnread,
        seenNoticeUnread: _seenNoticeUnread,
        primed: _primed,
      );
      _seenPm = diff.seenPm;
      _seenNoticeUnread = diff.seenNoticeUnread;
      _unread = diff.unread;
      _primed = true;
      _lastError = null;
      _lastCheckedAt = DateTime.now();

      // 前台不弹系统通知：用户已经打开 App，角标足够；后台才值得打扰。
      final foreground =
          WidgetsBinding.instance.lifecycleState == null ||
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
      if (!foreground) {
        for (final notice in diff.notices) {
          await MessageNotifier.show(
            id: notice.id,
            title: notice.title,
            body: notice.body,
            route: notice.route,
          );
        }
      }
    } finally {
      _polling = false;
      notifyListeners();
    }
  }

  /// 手动发一条测试通知，让用户在设置页确认链路通不通。
  Future<bool> sendTestNotification() async {
    final granted = await MessageNotifier.requestPermission();
    if (!granted) {
      _lastError = '系统通知权限未授予';
      notifyListeners();
      return false;
    }
    return MessageNotifier.show(
      id: 990002,
      title: 'MT论坛消息提醒',
      body: '通知已就绪，有新私信或回复时会在这里提醒你',
      route: jsonEncode({'type': 'notices'}),
    );
  }

  /// 解析原生透传的路由，界面层据此跳转。
  static Map<String, dynamic>? decodeRoute(String raw) {
    try {
      final value = jsonDecode(raw);
      if (value is Map<String, dynamic>) return value;
    } catch (_) {
      // 老版本或异常数据：当作无法识别。
    }
    return null;
  }
}
