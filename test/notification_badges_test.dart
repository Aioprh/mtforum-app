import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mt_forum/services/message_watch.dart';
import 'package:mt_forum/ui/pages/notifications_page.dart';

/// 消息中心要把未读数画在对应分类上，而不是只给一个总数字。
void main() {
  tearDown(() {
    MessageWatch.instance.debugSetCounts();
  });

  testWidgets('分类角标显示私信与各类提醒的未读数', (tester) async {
    MessageWatch.instance.debugSetCounts(
      pm: 2,
      notices: {'mypost': 3, 'interactive': 1},
    );

    await tester.pumpWidget(const MaterialApp(home: NotificationsPage()));
    await tester.pump();

    expect(find.text('我的消息'), findsOneWidget);
    expect(find.text('我的帖子'), findsOneWidget);
    expect(find.text('坛友互动'), findsOneWidget);

    expect(find.text('2'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);

    // 「系统提醒 / 应用提醒」没有未读，不该出现角标数字。
    expect(find.text('0'), findsNothing);
  });

  testWidgets('没有未读时分类行不画角标', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: NotificationsPage()));
    await tester.pump();

    expect(find.byType(Badge), findsNothing);
  });
}
