import 'package:flutter/material.dart';

import '../../core/app_config.dart';
import '../../data/models.dart';
import '../../services/message_watch.dart';
import '../../state/app_state.dart';
import '../widgets/glass_app_bar.dart';
import '../widgets/sign_in_badge.dart';
import '../widgets/thread_feed.dart';
import '../widgets/user_avatar.dart';
import 'about_page.dart';
import 'black_house_page.dart';
import 'block_list_page.dart';
import 'browse_history_page.dart';
import 'credit_page.dart';
import 'friends_page.dart';
import 'followers_page.dart';
import 'following_page.dart';
import 'login_page.dart';
import 'notifications_page.dart';
import 'notification_settings_page.dart';
import 'privacy_settings_page.dart';
import 'profile_settings_page.dart';
import 'liquid_glass_sheet.dart';
import 'rename_request_page.dart';
import 'user_group_page.dart';
import 'pm_list_page.dart';
import 'rankings_page.dart';
import 'site_features_page.dart';
import 'tags_page.dart';
import 'download_manager_page.dart';
import 'mcp_page.dart';
import 'offline_cache_page.dart';
import 'update_sheet.dart';
import 'user_page.dart';
import '../navigation/app_routes.dart';
import '../widgets/cookie_dialog.dart';
import '../widgets/glass_dialog.dart';
import '../widgets/read_palette_sheet.dart';

/// 个人中心：账号信息、我的主题 / 回复 / 收藏、外观与退出。
class ProfilePage extends StatefulWidget {
  const ProfilePage({super.key});

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    if (AppState.instance.isLoggedIn && AppState.instance.profile == null) {
      AppState.instance.refreshProfile();
    }
  }

  Future<void> _refresh() async {
    if (!AppState.instance.isLoggedIn) return;
    await AppState.instance.refreshProfile(silent: false);
  }

  Future<void> _openLogin() async {
    final ok = await Navigator.of(context)
        .push<bool>(noSwipeRoute(builder: (_) => const LoginPage()));
    if (ok == true && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('登录成功')));
    }
  }

  Future<void> _copyCookie() async {
    final copied = await showCookieDialog(context);
    if (!mounted || !copied) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Cookie 已复制到剪贴板')));
  }

  Future<void> _logout() async {
    final confirmed = await showGlassDialog<bool>(
      context: context,
      builder: (context) => GlassDialog(
        title: const Text('退出登录'),
        content: const Text('退出后将无法发帖、回复与收藏，确定要退出吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('退出'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await AppState.instance.logout();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('已退出登录')));
  }

  Future<void> _pickTheme() async {
    final current = AppState.instance.themeMode;
    final options = <(ThemeMode, String, IconData)>[
      (ThemeMode.system, '跟随系统', Icons.brightness_auto_rounded),
      (ThemeMode.light, '浅色模式', Icons.light_mode_rounded),
      (ThemeMode.dark, '深色模式', Icons.dark_mode_rounded),
    ];
    final mode = await showModalBottomSheet<ThemeMode>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 4, 20, 10),
              child: Text(
                '主题外观',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
            ),
            for (final option in options)
              ListTile(
                leading: Icon(option.$3),
                title: Text(option.$2),
                trailing: current == option.$1
                    ? const Icon(Icons.check_rounded)
                    : null,
                onTap: () => Navigator.pop(context, option.$1),
              ),
            const SizedBox(height: 10),
          ],
        ),
      ),
    );
    if (mode != null) await AppState.instance.setThemeMode(mode);
  }

  /// 「液态玻璃」总入口。
  ///
  /// 面板本身搬到 `liquid_glass_sheet.dart`：一张卡一节，总开关在最上面，
  /// 这里只负责把调好的值写回 AppState。
  Future<void> _pickLiquidGlass() async {
    final appState = AppState.instance;
    final result = await showLiquidGlassSheet(context);
    if (result == null) return;
    await appState.setGlassEnabled(result.glassEnabled);
    await appState.setFloatingGlassNav(result.navEnabled);
    await appState.setFloatingGlassNavAppearance(
      opacity: result.navOpacity,
      blur: result.navBlur,
    );
    await appState.setComposeGlassAppearance(
      opacity: result.composeOpacity,
      blur: result.composeBlur,
    );
    await appState.setThreadGlassAppearance(
      opacity: result.threadOpacity,
      blur: result.threadBlur,
    );
  }

  Future<void> _pickThemeColor() async {
    const colors = <(String, Color)>[
      ('薄荷绿', Color(0xFF12B76A)),
      ('海洋蓝', Color(0xFF2878D0)),
      ('天空蓝', Color(0xFF039BE5)),
      ('薰衣草紫', Color(0xFF8B5CF6)),
      ('玫瑰粉', Color(0xFFE84A8A)),
      ('珊瑚红', Color(0xFFE45454)),
      ('琥珀橙', Color(0xFFEF8B2C)),
      ('日落金', Color(0xFFC49A18)),
      ('青碧色', Color(0xFF009688)),
      ('石墨灰', Color(0xFF607080)),
    ];
    final current = AppState.instance.themeSeedColor;
    final selected = await showModalBottomSheet<Color>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '选择主题色',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 6),
              Text(
                '更改后会立即应用，并自动保存',
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 18),
              Wrap(
                spacing: 12,
                runSpacing: 14,
                children: [
                  for (final option in colors)
                    SizedBox(
                      width: 88,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () => Navigator.pop(context, option.$2),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Column(
                            children: [
                              Container(
                                width: 44,
                                height: 44,
                                decoration: BoxDecoration(
                                  color: option.$2,
                                  shape: BoxShape.circle,
                                  border:
                                      current.toARGB32() == option.$2.toARGB32()
                                      ? Border.all(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .onSurface,
                                          width: 3,
                                        )
                                      : null,
                                ),
                                child:
                                    current.toARGB32() == option.$2.toARGB32()
                                    ? const Icon(
                                        Icons.check_rounded,
                                        color: Colors.white,
                                      )
                                    : null,
                              ),
                              const SizedBox(height: 6),
                              Text(
                                option.$1,
                                style: const TextStyle(fontSize: 12),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (selected != null) await AppState.instance.setThemeSeedColor(selected);
  }

  void _openPersonal(
    String title,
    String path,
    Map<String, String> query,
    String emptyText, {
    bool replies = false,
  }) {
    Navigator.of(context).push(
      appRoute(
        builder: (_) => _PersonalThreadsPage(
          title: title,
          path: path,
          query: query,
          emptyText: emptyText,
          replies: replies,
        ),
      ),
    );
  }

  void _openPage(Widget page) {
    Navigator.of(context).push(appRoute(builder: (_) => page));
  }

  void _openMyLevel() {
    _openPage(const UserGroupPage());
  }

  void _openMySpace() {
    final profile = AppState.instance.profile;
    if (profile == null || profile.uid <= 0) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('资料加载中，请稍后重试')));
      _refresh();
      return;
    }
    _openPage(UserPage(uid: profile.uid, name: profile.username));
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final scheme = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: Listenable.merge([AppState.instance, MessageWatch.instance]),
      builder: (context, _) {
        final state = AppState.instance;
        final watch = MessageWatch.instance;
        final unread = watch.unread;
        final profile = state.profile;
        final topInset = glassTopInset(context);
        return Scaffold(
          // 资料卡和菜单从玻璃顶栏背后滚过。
          extendBodyBehindAppBar: true,
          appBar: GlassAppBar(
            title: const Text('我的'),
            actions: [
              if (state.isLoggedIn)
                IconButton(
                  tooltip: '刷新资料',
                  onPressed: state.profileLoading ? null : _refresh,
                  icon: const Icon(Icons.refresh_rounded),
                ),
            ],
          ),
          body: RefreshIndicator(
            onRefresh: _refresh,
            edgeOffset: topInset,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(
                parent: BouncingScrollPhysics(),
              ),
              // 悬浮玻璃底栏浮在页面之上，末尾多留一段，否则最后一项被压住。
              padding: EdgeInsets.fromLTRB(
                16,
                topInset + 6,
                16,
                30 + floatingNavSpace(context),
              ),
              children: [
                if (state.isLoggedIn) ...[
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _openMySpace,
                    child: _profileHeader(
                      scheme,
                      profile,
                      state.profileLoading,
                    ),
                  ),
                  const SizedBox(height: 18),
                  // 账号自身的东西排在最前：改资料、看等级、管隐私，这些是
                  // 「我的」页面里唯一点进去只影响自己账号的入口。
                  _menuGroup(scheme, [
                    _MenuItem(Icons.badge_outlined, '资料设置', () {
                      _openPage(const ProfileSettingsPage());
                    }),
                    _MenuItem(
                      Icons.drive_file_rename_outline_rounded,
                      '改名申请',
                      () {
                        _openPage(const RenameRequestPage());
                      },
                    ),
                    _MenuItem(Icons.visibility_outlined, '隐私筛选', () {
                      _openPage(const PrivacySettingsPage());
                    }),
                    _MenuItem(
                      Icons.military_tech_outlined,
                      '我的等级',
                      _openMyLevel,
                    ),
                    _MenuItem(Icons.toll_outlined, '积分', () {
                      _openPage(const CreditPage());
                    }),
                  ]),
                  const SizedBox(height: 14),
                  _menuGroup(scheme, [
                    _MenuItem(Icons.article_outlined, '我的主题', () {
                      _openPersonal('我的主题', 'home.php', {
                        'mod': 'space',
                        'do': 'thread',
                        'view': 'me',
                        'type': 'thread',
                        'from': 'space',
                        'mobile': '2',
                      }, '你还没有发布过主题');
                    }),
                    _MenuItem(Icons.chat_bubble_outline_rounded, '我的回复', () {
                      _openPersonal(
                        '我的回复',
                        'home.php',
                        {
                          'mod': 'space',
                          'do': 'thread',
                          'view': 'me',
                          'type': 'reply',
                          'from': 'space',
                          'mobile': '2',
                        },
                        '你还没有回复过帖子',
                        replies: true,
                      );
                    }),
                    _MenuItem(Icons.star_outline_rounded, '我的收藏', () {
                      _openPersonal('我的收藏', 'home.php', {
                        'mod': 'space',
                        'do': 'favorite',
                        'view': 'me',
                        'mobile': '2',
                      }, '你还没有收藏帖子');
                    }),
                    _MenuItem(Icons.history_rounded, '浏览历史', () {
                      _openPage(const BrowseHistoryPage());
                    }),
                  ]),
                  const SizedBox(height: 14),
                  _menuGroup(scheme, [
                    _MenuItem(
                      Icons.notifications_none_rounded,
                      '消息通知',
                      () {
                        _openPage(const NotificationsPage());
                      },
                      badge: unread,
                      trailing: unread > 0 ? '$unread 条未读' : null,
                    ),
                    _MenuItem(Icons.tune_rounded, '消息提醒设置', () {
                      _openPage(const NotificationSettingsPage());
                    }),
                    _MenuItem(
                      Icons.mail_outline_rounded,
                      '私信',
                      () {
                        _openPage(const PmListPage());
                      },
                      badge: watch.pmUnread,
                    ),
                    _MenuItem(Icons.group_outlined, '我的好友', () {
                      _openPage(const FriendsPage());
                    }),
                    _MenuItem(Icons.person_add_alt_1_rounded, '我的关注', () {
                      _openPage(const FollowingPage());
                    }),
                    _MenuItem(Icons.people_alt_outlined, '我的粉丝', () {
                      _openPage(const FollowersPage());
                    }),
                    _MenuItem(Icons.gavel_rounded, '小黑屋', () {
                      _openPage(const BlackHousePage());
                    }),
                  ]),
                  const SizedBox(height: 14),
                ] else ...[
                  _loginCard(scheme),
                  const SizedBox(height: 18),
                ],
                _menuGroup(scheme, [
                  _MenuItem(Icons.leaderboard_outlined, '排行榜', () {
                    _openPage(const RankingsPage());
                  }),
                  _MenuItem(Icons.sell_outlined, '标签', () {
                    _openPage(const TagsPage());
                  }),
                  _MenuItem(Icons.download_for_offline_outlined, '下载管理', () {
                    _openPage(const DownloadManagerPage());
                  }),
                  _MenuItem(Icons.block_rounded, '屏蔽管理', () {
                    _openPage(const BlockListPage());
                  }),
                  // 未登录时「我的收藏」那一组不可见，这里保留一个入口，
                  // 浏览历史是纯本地数据，游客也该能翻。
                  if (!state.isLoggedIn)
                    _MenuItem(Icons.history_rounded, '浏览历史', () {
                      _openPage(const BrowseHistoryPage());
                    }),
                  _MenuItem(Icons.offline_pin_outlined, '离线缓存', () {
                    _openPage(const OfflineCachePage());
                  }),
                  _MenuItem(Icons.apps_rounded, '更多站点功能', () {
                    _openPage(const SiteFeaturesPage());
                  }),
                  _MenuItem(Icons.smart_toy_outlined, 'MCP 服务', () {
                    _openPage(const McpPage());
                  }),
                ]),
                const SizedBox(height: 14),
                _menuGroup(scheme, [
                  _MenuItem(Icons.palette_outlined, '主题外观', _pickTheme),
                  _MenuItem(Icons.color_lens_outlined, '主题颜色', _pickThemeColor),
                  _MenuItem(
                    Icons.format_color_text_rounded,
                    '阅读配色',
                    () => showReadPaletteSheet(context),
                  ),
                  _MenuItem(
                    Icons.blur_on_rounded,
                    '液态玻璃',
                    _pickLiquidGlass,
                    trailing: AppState.instance.glassEnabled ? '已开启' : '已关闭',
                  ),
                  _MenuItem(
                    Icons.system_update_alt_rounded,
                    '检查更新',
                    () => checkForUpdates(context),
                    trailing: AppConfig.versionLabel,
                  ),
                  _MenuItem(Icons.info_outline_rounded, '关于本应用', () {
                    Navigator.of(context)
                        .push(appRoute(builder: (_) => const AboutPage()));
                  }),
                ]),
                if (state.isLoggedIn) ...[
                  const SizedBox(height: 14),
                  _menuGroup(scheme, [
                    _MenuItem(Icons.key_outlined, '复制 Cookie', _copyCookie),
                    _MenuItem(
                      Icons.logout_rounded,
                      '退出登录',
                      _logout,
                      danger: true,
                    ),
                  ]),
                ],
                const SizedBox(height: 26),
                Text(
                  'MT论坛 · ${state.isLoggedIn ? '已登录' : '未登录'}',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 11, color: scheme.outline),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _loginCard(ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 20, 18, 18),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: scheme.primary.withValues(alpha: 0.14)),
      ),
      child: Column(
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.14),
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.person_rounded, size: 30, color: scheme.primary),
          ),
          const SizedBox(height: 12),
          const Text(
            '登录 MT论坛账号',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 5),
          Text(
            '发帖、回复、收藏与查看个人主页',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 16),
          FilledButton(onPressed: _openLogin, child: const Text('立即登录')),
        ],
      ),
    );
  }

  Widget _profileHeader(
    ColorScheme scheme,
    UserProfile? profile,
    bool loading,
  ) {
    final stats = <(String, String)>[
      ('主题', profile?.posts ?? ''),
      ('回复', profile?.replies ?? ''),
      ('金币', profile?.credits ?? ''),
      ('粉丝', profile?.followers ?? ''),
    ];
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 14),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Column(
        children: [
          Row(
            children: [
              UserAvatar(
                url: profile?.avatar ?? '',
                name: profile?.username ?? '',
                size: 58,
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      profile?.username.isNotEmpty == true
                          ? profile!.username
                          : 'MT论坛用户',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        if (profile?.group.isNotEmpty == true)
                          _tag(scheme, profile!.group, scheme.primary),
                        if (profile?.level.isNotEmpty == true)
                          _tag(scheme, profile!.level, scheme.tertiary),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      [
                        if (profile != null && profile.uid > 0)
                          'UID ${profile.uid}',
                        if (profile?.regTime.isNotEmpty == true)
                          '注册于 ${profile!.regTime}',
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (loading)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: scheme.outline,
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              for (final stat in stats)
                Expanded(
                  child: Column(
                    children: [
                      Text(
                        stat.$2.isEmpty ? '—' : stat.$2,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        stat.$1,
                        style: TextStyle(
                          fontSize: 10.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          // 自动签到是静默跑的，不给个位置用户根本不知道今天签没签。
          Padding(
            padding: const EdgeInsets.only(top: 14),
            child: SignInBadge(
              signedIn: AppState.instance.signedInToday,
              busy: AppState.instance.signingIn,
              onSignIn: _manualSignIn,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _manualSignIn() async {
    final message = await AppState.instance.signInNow();
    if (!mounted || message == null) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Widget _tag(ColorScheme scheme, String text, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(7),
    ),
    child: Text(
      text,
      style: TextStyle(fontSize: 10, color: color, fontWeight: FontWeight.w700),
    ),
  );

  Widget _menuGroup(ColorScheme scheme, List<_MenuItem> items) {
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Material(
        // ListTile 的水波纹要画在最近的 Material 上，直接放在带背景色的
        // DecoratedBox 里会被遮住（框架会因此报断言），垫一层透明的就行。
        type: MaterialType.transparency,
        child: Column(
          children: [
            for (var i = 0; i < items.length; i++) ...[
              if (i > 0)
                Divider(
                  height: 1,
                  color: scheme.outlineVariant.withValues(alpha: 0.45),
                ),
              ListTile(
                leading: items[i].badge > 0
                    ? Badge(
                        label: Text(
                          items[i].badge > 99 ? '99+' : '${items[i].badge}',
                        ),
                        backgroundColor: scheme.error,
                        child: Icon(
                          items[i].icon,
                          size: 21,
                          color: items[i].danger
                              ? scheme.error
                              : scheme.onSurfaceVariant,
                        ),
                      )
                    : Icon(
                        items[i].icon,
                        size: 21,
                        color: items[i].danger
                            ? scheme.error
                            : scheme.onSurfaceVariant,
                      ),
                title: Text(
                  items[i].label,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: items[i].danger ? scheme.error : scheme.onSurface,
                  ),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (items[i].trailing != null) ...[
                      Text(
                        items[i].trailing!,
                        style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(width: 2),
                    ],
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 20,
                      color: scheme.outline,
                    ),
                  ],
                ),
                onTap: items[i].onTap,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _MenuItem {
  const _MenuItem(
    this.icon,
    this.label,
    this.onTap, {
    this.danger = false,
    this.trailing,
    this.badge = 0,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool danger;

  /// 右侧箭头前的状态文字，比如液态玻璃的「已开启 / 已关闭」。
  final String? trailing;

  /// 图标上的未读角标；0 表示不显示。
  final int badge;
}

/// 个人主题 / 回复 / 收藏列表。
class _PersonalThreadsPage extends StatelessWidget {
  const _PersonalThreadsPage({
    required this.title,
    required this.path,
    required this.query,
    required this.emptyText,
    this.replies = false,
  });

  final String title;
  final String path;
  final Map<String, String> query;
  final String emptyText;

  /// 回复列表的结构与主题列表不同（链接是 findpost），单独走回复解析。
  final bool replies;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: GlassAppBar(title: Text(title)),
      body: SafeArea(
        top: false,
        child: ThreadFeed(
          loader: (page) => replies
              ? AppState.instance.repo.fetchMyReplies(page: page)
              : AppState.instance.repo.fetchPersonalList(
                  path,
                  query: {...query, 'page': '$page'},
                ),
          emptyText: emptyText,
          padding: glassPagePadding(context, top: 10),
        ),
      ),
    );
  }
}
