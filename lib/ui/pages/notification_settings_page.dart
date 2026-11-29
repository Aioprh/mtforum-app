import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/message_notifier.dart';
import '../../services/message_watch.dart';
import '../../state/app_state.dart';
import '../widgets/glass_app_bar.dart';
import '../widgets/glass_controls.dart';

/// 消息通知设置：开关、权限、后台状态与手动检测。
///
/// 提醒本身完全在本机完成：前台服务把进程按住，定时拉一次私信与提醒列表，
/// 有新内容才弹系统通知。没有接入第三方推送，也不上传任何设备信息。
class NotificationSettingsPage extends StatefulWidget {
  const NotificationSettingsPage({super.key});

  @override
  State<NotificationSettingsPage> createState() =>
      _NotificationSettingsPageState();
}

class _NotificationSettingsPageState extends State<NotificationSettingsPage> {
  bool _permission = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    MessageWatch.instance.addListener(_onChanged);
    unawaited(_refreshPermission());
    // 从别处回到这个页面时，服务可能已经被系统收掉，对齐一次。
    unawaited(MessageWatch.instance.sync());
  }

  @override
  void dispose() {
    MessageWatch.instance.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _refreshPermission() async {
    final granted = await MessageNotifier.canPost();
    if (mounted && granted != _permission) {
      setState(() => _permission = granted);
    }
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _toggle(bool value) async {
    if (_busy) return;
    setState(() => _busy = true);
    final ok = await MessageWatch.instance.setEnabled(value);
    await _refreshPermission();
    if (!mounted) return;
    setState(() => _busy = false);
    if (value && !ok) {
      _toast(MessageWatch.instance.lastError ?? '开启失败，请检查系统设置');
    } else if (value) {
      _toast('已开启，有新消息会在通知栏提醒');
    }
  }

  Future<void> _checkNow() async {
    if (!AppState.instance.isLoggedIn) {
      _toast('请先登录');
      return;
    }
    setState(() => _busy = true);
    await MessageWatch.instance.checkNow(force: true);
    if (!mounted) return;
    setState(() => _busy = false);
    _toast('检测完成，当前 ${MessageWatch.instance.unread} 条未读');
  }

  Future<void> _sendTest() async {
    final ok = await MessageWatch.instance.sendTestNotification();
    if (!mounted) return;
    _toast(ok ? '已发送测试通知，请下拉通知栏查看' : '发送失败，请先允许通知权限');
    await _refreshPermission();
  }

  String _checkedText() {
    final at = MessageWatch.instance.lastCheckedAt;
    if (at == null) return '尚未检测';
    String two(int value) => value.toString().padLeft(2, '0');
    return '上次检测 ${two(at.hour)}:${two(at.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final watch = MessageWatch.instance;
    final loggedIn = AppState.instance.isLoggedIn;

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: const GlassAppBar(title: Text('消息通知')),
      body: ListView(
        padding: glassPagePadding(context, top: 16),
        children: [
          GlassCard(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.12),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.notifications_active_rounded,
                    color: scheme.primary,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '新私信与回复提醒',
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '开启后会定时检查新私信、帖子回复与 @ 提醒，'
                        '有新内容时在通知栏提示，点击直接进入对应页面。',
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          GlassCard(
            child: Column(
              children: [
                SwitchListTile(
                  value: watch.enabled,
                  onChanged: _busy || !loggedIn ? null : _toggle,
                  secondary: Icon(
                    watch.enabled
                        ? Icons.notifications_rounded
                        : Icons.notifications_off_outlined,
                    color: watch.enabled ? scheme.primary : scheme.outline,
                  ),
                  title: const Text('开启消息通知',
                      style: TextStyle(fontSize: 14.5)),
                  subtitle: Text(
                    loggedIn ? '关闭后不再后台检测，也不弹通知' : '登录后才能开启',
                    style: TextStyle(fontSize: 11.5, color: scheme.outline),
                  ),
                ),
                Divider(
                  height: 1,
                  color: scheme.outlineVariant.withValues(alpha: 0.5),
                ),
                _InfoRow(
                  icon: Icons.schedule_rounded,
                  label: _checkedText(),
                  trailing: Text(
                    '${watch.unread} 条未读',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: watch.unread > 0 ? scheme.primary : scheme.outline,
                    ),
                  ),
                ),
                _InfoRow(
                  icon: Icons.memory_rounded,
                  label: watch.running ? '后台检测运行中' : '后台检测未运行',
                  trailing: Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: watch.running
                          ? const Color(0xFF4CAF50)
                          : scheme.outlineVariant,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (!_permission) ...[
            const SizedBox(height: 12),
            GlassCard(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              child: Row(
                children: [
                  Icon(Icons.error_outline_rounded,
                      size: 19, color: scheme.error),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '系统通知权限未开启，弹不出提醒。',
                      style: TextStyle(fontSize: 12, color: scheme.error),
                    ),
                  ),
                  TextButton(
                    onPressed: () async {
                      final granted = await MessageNotifier.requestPermission();
                      await _refreshPermission();
                      if (!mounted) return;
                      if (!granted) {
                        // 系统不再弹授权框时，直接送到应用通知设置页。
                        await MessageNotifier.openSettings();
                        _toast('请在系统设置里允许「MT论坛」发送通知');
                      }
                    },
                    child: const Text('去授权'),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          GlassCard(
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.refresh_rounded, size: 21),
                  title: const Text('立即检测', style: TextStyle(fontSize: 14)),
                  subtitle: Text(
                    '马上拉一次私信与提醒，不影响后台定时',
                    style: TextStyle(fontSize: 11.5, color: scheme.outline),
                  ),
                  trailing: _busy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.chevron_right_rounded, size: 20),
                  onTap: _busy ? null : _checkNow,
                ),
                Divider(
                  height: 1,
                  color: scheme.outlineVariant.withValues(alpha: 0.5),
                ),
                ListTile(
                  leading: const Icon(Icons.notification_add_outlined, size: 21),
                  title: const Text('发送测试通知',
                      style: TextStyle(fontSize: 14)),
                  subtitle: Text(
                    '确认通知渠道与权限是否正常',
                    style: TextStyle(fontSize: 11.5, color: scheme.outline),
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded, size: 20),
                  onTap: _sendTest,
                ),
                Divider(
                  height: 1,
                  color: scheme.outlineVariant.withValues(alpha: 0.5),
                ),
                ListTile(
                  leading: const Icon(Icons.battery_saver_outlined, size: 21),
                  title: const Text('允许后台常驻',
                      style: TextStyle(fontSize: 14)),
                  subtitle: Text(
                    '部分手机会限制后台网络，加入电池优化白名单后更及时',
                    style: TextStyle(fontSize: 11.5, color: scheme.outline),
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded, size: 20),
                  onTap: () async {
                    await MessageNotifier.requestIgnoreBatteryOptimizations();
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Text(
              '检测完全在本机完成，只读取你的私信会话与提醒列表，'
              '不会上传任何内容。从最近任务划掉应用后后台检测会停止，'
              '重新打开会自动恢复；Android 的省电策略也可能让提醒延迟几分钟。',
              style: TextStyle(
                fontSize: 11,
                height: 1.6,
                color: scheme.outline,
              ),
            ),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.icon,
    required this.label,
    this.trailing,
  });

  final IconData icon;
  final String label;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 11, 16, 11),
      child: Row(
        children: [
          Icon(icon, size: 17, color: scheme.outline),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
            ),
          ),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}
