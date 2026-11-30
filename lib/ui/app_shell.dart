import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'dart:ui';

import '../state/app_state.dart';
import '../services/message_notifier.dart';
import '../services/message_watch.dart';

import 'pages/boards_page.dart';
import 'pages/compose_page.dart';
import 'pages/home_page.dart';
import 'pages/notifications_page.dart';
import 'pages/pm_chat_page.dart';
import 'pages/profile_page.dart';
import 'pages/update_sheet.dart';
import 'pages/search_page.dart';
import 'widgets/glass_compose_button.dart';
import 'widgets/measure_height.dart';
import 'navigation/app_routes.dart';

/// 主框架：底部四栏 + 发帖入口。
class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> with WidgetsBindingObserver {
  int _index = 0;
  DateTime? _lastBackPressedAt;

  Timer? _autoCheckTimer;

  /// 点系统通知的回调（热启动）；冷启动那一次从启动 Intent 里取。
  StreamSubscription<String>? _notificationTaps;

  /// 上一次自动检查的时刻。冷启动必查；从后台回来则隔半小时才再查，
  /// 免得用户来回切应用就把 GitHub 的匿名额度撞干净。
  DateTime? _lastUpdateCheck;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 点通知回到 App 时 Flutter 已经活着，路由由原生主动递过来。
    MessageNotifier.bind();
    _notificationTaps = MessageNotifier.taps.listen(_openNotificationRoute);
    // 冷启动那一次走启动 Intent，等首帧之后再取，Navigator 才稳。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_consumeLaunchRoute());
      // main 里那次检测可能早于登录态恢复，这里补一次对齐。
      unawaited(MessageWatch.instance.sync());
    });
    // 等首屏稳下来再查，别和首页的帖子请求抢带宽，也别一进来就弹窗。
    _autoCheckTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) _autoCheckUpdate();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _autoCheckTimer?.cancel();
    _notificationTaps?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    // 回到前台立刻对齐一次未读角标。
    unawaited(MessageWatch.instance.sync());
    final last = _lastUpdateCheck;
    // 启动时 Flutter 也会发一次 resumed，那次交给 initState 的定时器，
    // 这里只管「从后台切回来」，且半小时内不重复请求。
    if (last == null) return;
    if (DateTime.now().difference(last) >= const Duration(minutes: 30)) {
      _autoCheckUpdate();
    }
  }

  /// 冷启动：App 是被通知点开的，启动 Intent 里带着目标页面。
  Future<void> _consumeLaunchRoute() async {
    final raw = await MessageNotifier.consumeLaunchRoute();
    if (raw == null || !mounted) return;
    _openNotificationRoute(raw);
  }

  void _openNotificationRoute(String raw) {
    if (!mounted) return;
    final data = MessageWatch.decodeRoute(raw);
    if (data == null) return;
    switch (data['type']) {
      case 'pm':
        final uid = (data['uid'] as num?)?.toInt() ?? 0;
        if (uid <= 0) return;
        final name = (data['name'] as String?) ?? '';
        unawaited(
          Navigator.of(context)
              .push(appRoute(builder: (_) => PmChatPage(uid: uid, name: name)))
              .then((_) {
            if (mounted) unawaited(MessageWatch.instance.checkNow(force: true));
          }),
        );
      case 'notices':
        unawaited(
          Navigator.of(context)
              .push(appRoute(builder: (_) => const NotificationsPage()))
              .then((_) {
            if (mounted) unawaited(MessageWatch.instance.checkNow(force: true));
          }),
        );
    }
  }

  Future<void> _autoCheckUpdate() async {
    if (!mounted) return;
    _lastUpdateCheck = DateTime.now();
    // silent 只压掉「已是最新」的提示，有新版本照样弹更新面板。
    await checkForUpdates(context, silent: true);
  }

  late final List<Widget> _pages = [
    HomePage(onOpenSearch: () => setState(() => _index = 2)),
    const BoardsPage(),
    const SearchPage(),
    const ProfilePage(),
  ];

  Future<void> _openCompose() async {
    await Navigator.of(context)
        .push<bool>(noSwipeRoute(builder: (_) => const ComposePage()));
  }

  void _handleBack(bool didPop) {
    if (didPop) return;
    // 子页面由 Navigator 正常返回；只有根页面拦截系统返回手势。
    if (Navigator.of(context).canPop()) return;
    final now = DateTime.now();
    final last = _lastBackPressedAt;
    if (last != null && now.difference(last) <= const Duration(seconds: 2)) {
      unawaited(SystemNavigator.pop());
      return;
    }
    _lastBackPressedAt = now;
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('再按一次返回键退出应用'),
          duration: Duration(seconds: 2),
        ),
      );
  }

  /// 未读角标：只挂在「我的」上，消息入口在那一栏里。
  Widget _withUnreadBadge(Widget child, {Key? key}) {
    return AnimatedBuilder(
      key: key,
      animation: MessageWatch.instance,
      builder: (context, _) {
        final unread = MessageWatch.instance.unread;
        if (unread <= 0) return child;
        return Badge(
          label: Text(unread > 99 ? '99+' : '$unread'),
          offset: const Offset(5, -5),
          child: child,
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: Navigator.of(context).canPop(),
      onPopInvokedWithResult: (didPop, result) {
        _handleBack(didPop);
      },
      child: AnimatedBuilder(
        animation: AppState.instance,
        builder: (context, _) => Scaffold(
          extendBody: AppState.instance.floatingGlassNavActive,
          body: IndexedStack(index: _index, children: _pages),
          floatingActionButton: _index <= 1
              ? GlassComposeButton(onPressed: _openCompose)
              : null,
          bottomNavigationBar: AppState.instance.floatingGlassNavActive
              ? _buildFloatingGlassNav(context)
              : NavigationBar(
                  selectedIndex: _index,
                  onDestinationSelected: (value) =>
                      setState(() => _index = value),
                  destinations: [
                    const NavigationDestination(
                      icon: Icon(Icons.home_outlined),
                      selectedIcon: Icon(Icons.home_rounded),
                      label: '首页',
                    ),
                    const NavigationDestination(
                      icon: Icon(Icons.grid_view_outlined),
                      selectedIcon: Icon(Icons.grid_view_rounded),
                      label: '版块',
                    ),
                    const NavigationDestination(
                      icon: Icon(Icons.search_rounded),
                      selectedIcon: Icon(Icons.search_rounded),
                      label: '搜索',
                    ),
                    NavigationDestination(
                      icon: _withUnreadBadge(
                        const Icon(Icons.person_outline_rounded),
                      ),
                      selectedIcon: _withUnreadBadge(
                        const Icon(Icons.person_rounded),
                      ),
                      label: '我的',
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _buildFloatingGlassNav(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final glassOpacity = AppState.instance.floatingGlassNavOpacity;
    final glassBlur = AppState.instance.floatingGlassNavBlur;
    const items = [
      (Icons.home_outlined, Icons.home_rounded, '首页'),
      (Icons.grid_view_outlined, Icons.grid_view_rounded, '版块'),
      (Icons.search_rounded, Icons.search_rounded, '搜索'),
      (Icons.person_outline_rounded, Icons.person_rounded, '我的'),
    ];

    // 把底栏真实高度量出来给各页面用：列表末尾要补这么高，最后一张卡片
    // 才不会压进胶囊里（白卡片横穿玻璃，那块看着就像没有玻璃）。
    return MeasureHeight(
      onHeight: AppState.instance.setFloatingNavHeight,
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.fromLTRB(16, 0, 16, 10),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(30),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: glassBlur, sigmaY: glassBlur),
            child: Container(
              // 描边画在 foregroundDecoration 上：它叠在内容之上，顶部高光、按压反馈都压不住，胶囊边缘才不会出现「中间一段没有线」。
              // 外层补 1.2 的内边距，把描边占的位置还回来，内容不会顶到圆角。
              padding: const EdgeInsets.all(1.2),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(30),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: isDark
                      ? [
                          const Color(0xFF303945)
                              .withValues(alpha: glassOpacity),
                          const Color(0xFF171D26)
                              .withValues(alpha: glassOpacity * 0.64),
                        ]
                      : [
                          Colors.white.withValues(alpha: glassOpacity),
                          const Color(0xFFF1F5FA)
                              .withValues(alpha: glassOpacity * 0.64),
                        ],
                ),
                // 外侧只留投影。早先还叠了一层 1px 白色内高光，它在浅色下
                // 会把描边洗白成和背景一样，顶边看着就断了。
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: isDark ? 0.28 : 0.10),
                    blurRadius: 30,
                    spreadRadius: 0,
                    offset: const Offset(0, 12),
                  ),
                ],
              ),
              foregroundDecoration: BoxDecoration(
                borderRadius: BorderRadius.circular(30),
                border: Border.all(
                  // 半透明描边叠在白色卡片和浅灰背景上深浅不一，本身就
                  // 「不是一条线」；alpha 提上来，整条边才均匀。
                  color: (isDark ? Colors.white : scheme.outlineVariant)
                      .withValues(alpha: isDark ? 0.18 : 0.55),
                  width: 1.2,
                ),
              ),
              child: Stack(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 5,
                    ),
                    child: Row(
                      children: [
                        for (var i = 0; i < items.length; i++)
                          Expanded(
                            child: Semantics(
                              button: true,
                              selected: _index == i,
                              label: items[i].$3,
                              child: InkWell(
                                borderRadius: BorderRadius.circular(24),
                                onTap: () => setState(() => _index = i),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 240),
                                  curve: Curves.easeOutCubic,
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 7,
                                  ),
                                  decoration: BoxDecoration(
                                    gradient: _index == i
                                        ? LinearGradient(
                                            begin: Alignment.topLeft,
                                            end: Alignment.bottomRight,
                                            colors: [
                                              scheme.primary.withValues(
                                                alpha: isDark ? 0.22 : 0.10,
                                              ),
                                              scheme.primary.withValues(
                                                alpha: isDark ? 0.12 : 0.04,
                                              ),
                                            ],
                                          )
                                        : null,
                                    borderRadius: BorderRadius.circular(24),
                                    border: _index == i
                                        ? Border.all(
                                            color: scheme.primary.withValues(
                                              alpha: 0.18,
                                            ),
                                          )
                                        : null,
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      AnimatedSwitcher(
                                        duration: const Duration(
                                          milliseconds: 180,
                                        ),
                                        child: i == 3
                                            ? _withUnreadBadge(
                                                Icon(
                                                  _index == i
                                                      ? items[i].$2
                                                      : items[i].$1,
                                                  size: 22,
                                                  color: _index == i
                                                      ? scheme.primary
                                                      : scheme.onSurfaceVariant,
                                                ),
                                                key: ValueKey(
                                                  'nav-icon-$i-$_index',
                                                ),
                                              )
                                            : Icon(
                                                _index == i
                                                    ? items[i].$2
                                                    : items[i].$1,
                                                key: ValueKey(
                                                  'nav-icon-$i-$_index',
                                                ),
                                                size: 22,
                                                color: _index == i
                                                    ? scheme.primary
                                                    : scheme.onSurfaceVariant,
                                              ),
                                      ),
                                      const SizedBox(height: 3),
                                      Text(
                                        items[i].$3,
                                        maxLines: 1,
                                        style: TextStyle(
                                          fontSize: 11,
                                          height: 1.15,
                                          letterSpacing: 0.1,
                                          fontWeight: _index == i
                                              ? FontWeight.w700
                                              : FontWeight.w500,
                                          color: _index == i
                                              ? scheme.primary
                                              : scheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
