import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'core/app_config.dart';
import 'core/app_theme.dart';
import 'core/http_session.dart';
import 'core/block_list.dart';
import 'mcp/mcp_server.dart';
import 'services/message_watch.dart';
import 'services/silent_waf_verifier.dart';
import 'state/app_state.dart';
import 'ui/app_shell.dart';
import 'ui/navigation/app_routes.dart';
import 'ui/pages/security_verification_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await AppState.instance.bootstrapLocal();
  } catch (_) {
    // 本地缓存初始化失败也应进入应用。
  }
  // 屏蔽名单要在首屏渲染前就位，否则列表会先闪一下被屏蔽的内容。
  try {
    await BlockList.instance.load();
  } catch (_) {
    // 名单读不出来就当作没屏蔽，不影响正常浏览。
  }
  // 上次开着 MCP 服务的话，开机自动恢复监听；关着就只读一下配置。
  unawaited(McpServer.instance.load());
  // 消息提醒：登录后恢复应用内未读角标检测。
  unawaited(MessageWatch.instance.load());
  runApp(const MtForumApp());
  // 首帧之后 Activity 才把原生通道挂上，这时补一次保活对齐——
  // main 里那一次 start 可能因为通道还没就绪而静默失败。
  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(McpServer.instance.syncKeepAlive());
  });
}

class MtForumApp extends StatefulWidget {
  const MtForumApp({super.key});

  @override
  State<MtForumApp> createState() => _MtForumAppState();
}

class _MtForumAppState extends State<MtForumApp> with WidgetsBindingObserver {
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 站点升级为阿里云 ESA 滑块验证后，HttpSession 遇到验证页时会回调这里
    // 弹出应用内 WebView，用户滑过后 Cookie 自动同步回会话并重试原请求。
    HttpSession.instance.verificationHandler = _showVerification;
    HttpSession.instance.onVerificationIneffective =
        SilentWafVerifier.instance.markIneffective;
  }

  @override
  void dispose() {
    if (HttpSession.instance.verificationHandler == _showVerification) {
      HttpSession.instance.verificationHandler = null;
    }
    if (HttpSession.instance.onVerificationIneffective ==
        SilentWafVerifier.instance.markIneffective) {
      HttpSession.instance.onVerificationIneffective = null;
    }
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  bool _verificationPageOpen = false;

  Future<bool> _showVerification() async {
    // 先在后台用 Headless WebView 自动尝试滑块验证，全程不打扰用户；
    // 只有风控坚持要求人工滑块时才弹出可见验证页兜底。
    if (Platform.isAndroid) {
      final silentOk = await SilentWafVerifier.instance
          .attempt()
          .timeout(const Duration(seconds: 12), onTimeout: () => false);
      if (silentOk) return true;
    }
    // 兜底页面已经开着时不要叠第二层，避免重复路由。
    if (_verificationPageOpen) return false;
    final navigator = _navigatorKey.currentState;
    if (navigator == null) return false;
    _verificationPageOpen = true;
    try {
      final passed = await navigator.push<bool>(
        appRoute(builder: (_) => const SecurityVerificationPage()),
      );
      return passed == true;
    } finally {
      _verificationPageOpen = false;
    }
  }

  /// 回到前台补一次对齐：后台期间监听可能被系统收掉、前台服务也可能被杀过，
  /// 这时界面上还写着「运行中」，实际已经连不上。重建比等用户重开页面靠谱。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(McpServer.instance.syncKeepAlive());
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: AppState.instance,
      builder: (context, _) => MaterialApp(
        title: AppConfig.appName,
        navigatorKey: _navigatorKey,
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light(AppState.instance.themeSeedColor),
        darkTheme: AppTheme.dark(AppState.instance.themeSeedColor),
        themeMode: AppState.instance.themeMode,
        locale: const Locale('zh', 'CN'),
        supportedLocales: const <Locale>[Locale('zh', 'CN'), Locale('en', 'US')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: const AppShell(),
      ),
    );
  }
}
