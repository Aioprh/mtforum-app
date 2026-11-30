import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/message_watch.dart';
import '../../state/app_state.dart';
import '../widgets/glass_app_bar.dart';
import '../widgets/glass_controls.dart';

/// 消息提醒设置：应用内未读角标、检测状态与手动刷新。
///
/// 这里不再涉及系统通知：新私信和提醒只在应用内以角标呈现，
/// 点角标进入对应列表，再点某一条就落到具体的会话或楼层。
class NotificationSettingsPage extends StatefulWidget {
  const NotificationSettingsPage({super.key});

  @override
  State<NotificationSettingsPage> createState() =>
      _NotificationSettingsPageState();
}

class _NotificationSettingsPageState extends State<NotificationSettingsPage> {
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    MessageWatch.instance.addListener(_onChanged);
    // 进页面顺手对齐一次，角标数字不该停在上次离开时的状态。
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
    if (!mounted) return;
    setState(() => _busy = false);
    if (value && !ok) {
      _toast(MessageWatch.instance.lastError ?? '开启失败');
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
    final watch = MessageWatch.instance;
    _toast(
      watch.lastError ??
          (watch.unread > 0 ? '检测完成，当前 ${watch.unread} 条未读' : '检测完成，暂无未读消息'),
    );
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
      appBar: const GlassAppBar(title: Text('消息提醒设置')),
      body: ListView(
        padding: glassPagePadding(context, top: 16),
        children: [
          GlassCard(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
            child: Row(
              children: [
                Container(
                  width: 52,
                  height: 52,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.12),
                    shape: BoxShape.circle,
                  ),
                  child: Text(
                    watch.unread > 99 ? '99+' : '${watch.unread}',
                    style: TextStyle(
                      fontSize: watch.unread > 99 ? 14 : 20,
                      fontWeight: FontWeight.w800,
                      color: scheme.primary,
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '未读消息角标',
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '有未读私信或提醒时，首页铃铛、底栏「我的」和消息提醒页会显示数字角标；'
                        '点进去就能看到对应消息。',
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
                        ? Icons.mark_email_unread_rounded
                        : Icons.mark_email_read_outlined,
                    color: watch.enabled ? scheme.primary : scheme.outline,
                  ),
                  title: const Text('显示未读角标',
                      style: TextStyle(fontSize: 14.5)),
                  subtitle: Text(
                    loggedIn ? '关闭后不再检查，也不显示角标' : '登录后才能开启',
                    style: TextStyle(fontSize: 11.5, color: scheme.outline),
                  ),
                ),
                Divider(
                  height: 1,
                  color: scheme.outlineVariant.withValues(alpha: 0.5),
                ),
                _InfoRow(
                  icon: Icons.mail_outline_rounded,
                  label: '未读私信会话',
                  trailing: _Count(value: watch.pmUnread),
                ),
                _InfoRow(
                  icon: Icons.notifications_none_rounded,
                  label: '未读提醒',
                  trailing: _Count(value: watch.noticeUnread),
                ),
                _InfoRow(
                  icon: Icons.schedule_rounded,
                  label: _checkedText(),
                  trailing: Text(
                    watch.unread > 0 ? '共 ${watch.unread} 条' : '暂无未读',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color:
                          watch.unread > 0 ? scheme.primary : scheme.outline,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          GlassCard(
            child: ListTile(
              leading: const Icon(Icons.refresh_rounded, size: 21),
              title: const Text('立即检测', style: TextStyle(fontSize: 14)),
              subtitle: Text(
                '马上拉一次私信与提醒，更新角标',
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
          ),
          const SizedBox(height: 14),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Text(
              '角标只在本应用内显示，不会发送手机通知。打开应用时每 3 分钟检查一次，'
              '回到前台会立即刷新；从最近任务划掉应用后不再检测，重新打开会自动恢复。',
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

class _Count extends StatelessWidget {
  const _Count({required this.value});

  final int value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (value <= 0) {
      return Text(
        '0',
        style: TextStyle(fontSize: 12, color: scheme.outline),
      );
    }
    return Container(
      constraints: const BoxConstraints(minWidth: 22),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: scheme.error,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        value > 99 ? '99+' : '$value',
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          color: scheme.onError,
          height: 1.2,
        ),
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
