import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mt_forum/ui/widgets/app_bottom_nav.dart';

/// 底栏：两种形态共用一份配置，切换有滑动指示块，角标跟着未读数走。
void main() {
  final unread = ValueNotifier<int>(0);
  final items = [
    const AppNavItem(
      icon: Icons.home_outlined,
      selectedIcon: Icons.home_rounded,
      label: '首页',
    ),
    const AppNavItem(
      icon: Icons.grid_view_outlined,
      selectedIcon: Icons.grid_view_rounded,
      label: '版块',
    ),
    const AppNavItem(
      icon: Icons.search_rounded,
      selectedIcon: Icons.search_rounded,
      label: '搜索',
    ),
    AppNavItem(
      icon: Icons.person_outline_rounded,
      selectedIcon: Icons.person_rounded,
      label: '我的',
      badge: unread,
      badgeCount: () => unread.value,
    ),
  ];

  Future<ValueNotifier<int>> pump(
    WidgetTester tester, {
    required bool floating,
  }) async {
    final index = ValueNotifier<int>(0);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          bottomNavigationBar: ValueListenableBuilder<int>(
            valueListenable: index,
            builder: (context, value, _) => AppBottomNav(
              items: items,
              currentIndex: value,
              onSelected: (i) => index.value = i,
              floating: floating,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return index;
  }

  setUp(() => unread.value = 0);

  testWidgets('悬浮底栏：点击切换，指示块滑到新位置', (tester) async {
    final index = await pump(tester, floating: true);
    final indicator = find.byType(AnimatedPositioned);
    expect(indicator, findsOneWidget);
    final before = tester.getRect(indicator);

    await tester.tap(find.text('搜索'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final mid = tester.getRect(indicator);
    await tester.pumpAndSettle();
    final after = tester.getRect(indicator);

    expect(index.value, 2);
    expect(mid.left, greaterThan(before.left), reason: '中途应在移动，而不是瞬移');
    expect(mid.left, lessThan(after.left));
    expect(after.center.dx, closeTo(tester.getCenter(find.text('搜索')).dx, 2));
  });

  testWidgets('悬浮底栏：内容区高度固定，外部占位可以算准', (tester) async {
    await pump(tester, floating: true);
    final capsule = find.byWidgetPredicate(
      (w) => w is SizedBox && w.height == AppBottomNav.capsuleContentHeight,
    );
    expect(capsule, findsOneWidget);
  });

  testWidgets('角标：有未读才出现，超过 99 显示 99+', (tester) async {
    await pump(tester, floating: true);
    expect(find.text('5'), findsNothing);

    unread.value = 5;
    await tester.pumpAndSettle();
    expect(find.text('5'), findsOneWidget);

    unread.value = 120;
    await tester.pumpAndSettle();
    expect(find.text('99+'), findsOneWidget);

    unread.value = 0;
    await tester.pumpAndSettle();
    final scale = tester.widget<AnimatedScale>(
      find
          .ancestor(of: find.text(''), matching: find.byType(AnimatedScale))
          .first,
    );
    expect(scale.scale, 0);
  });

  testWidgets('普通底栏同样能切换并显示角标', (tester) async {
    unread.value = 2;
    final index = await pump(tester, floating: false);
    expect(find.byType(NavigationBar), findsOneWidget);
    await tester.tap(find.text('版块'));
    await tester.pumpAndSettle();
    expect(index.value, 1);
    expect(find.text('2'), findsWidgets);
  });

  testWidgets('读屏能读到每一项和选中状态', (tester) async {
    final handle = tester.ensureSemantics();
    await pump(tester, floating: true);
    expect(
      tester.getSemantics(find.bySemanticsLabel('首页')),
      matchesSemantics(
        label: '首页',
        isButton: true,
        isSelected: true,
        hasSelectedState: true,
        hasTapAction: true,
      ),
    );
    handle.dispose();
  });
}
