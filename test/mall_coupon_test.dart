import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mt_forum/ui/widgets/mall_coupon_view.dart';

/// 卡密状态页的文本解析与展示。
///
/// 线上问题：站点把时间、卡密、表头挤成一段纯文本，弹窗里显示成
/// `2026-12-03 19:09:31Z4BQDVH9P7TSOO1IOQE3BYZ294XTMIUT 卡密兑换时间`，
/// 用户根本分不清哪一串才是卡密。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('解析', () {
    test('截图里的真实文本：时间与折行的卡密拼回一条', () {
      const text = '2026-12-03 19:09:31Z4BQDVH9P7TSOO1IOQE3BY\n'
          'Z294XTMIUT 卡密兑换时间';

      final records = parseCouponRecords(text);

      expect(records, hasLength(1));
      expect(records.single.code, 'Z4BQDVH9P7TSOO1IOQE3BYZ294XTMIUT');
      expect(records.single.time, '2026-12-03 19:09:31');
      expect(records.single.note, contains('卡密兑换时间'));
    });

    test('表格拼接的「·」不进入卡密，也不留在说明里', () {
      const text = '2026-12-03 19:09:31 · Z4BQDVH9P7TSOO1IOQE3BY · 卡密兑换时间';

      final records = parseCouponRecords(text);

      expect(records, hasLength(1));
      expect(records.single.code, 'Z4BQDVH9P7TSOO1IOQE3BY');
      expect(records.single.note, isNot(contains('·')));
    });

    test('多条记录按时间切开', () {
      const text = '2026-12-03 19:09:31AAAA1111BBBB2222 卡密兑换时间\n'
          '2026-12-02 10:00:00CCCC3333DDDD4444 卡密兑换时间';

      final records = parseCouponRecords(text);

      expect(records, hasLength(2));
      expect(records[0].code, 'AAAA1111BBBB2222');
      expect(records[0].time, '2026-12-03 19:09:31');
      expect(records[1].code, 'CCCC3333DDDD4444');
      expect(records[1].time, '2026-12-02 10:00:00');
    });

    test('没有时间戳时，整页只有一串卡密也能认出来', () {
      final records = parseCouponRecords('Z4BQDVH9P7TSOO1IOQE3BY');

      expect(records, hasLength(1));
      expect(records.single.code, 'Z4BQDVH9P7TSOO1IOQE3BY');
      expect(records.single.hasTime, isFalse);
    });

    test('纯提示文字不硬凑成记录', () {
      expect(parseCouponRecords('您还没有兑换过此商品'), isEmpty);
      expect(parseCouponRecords(''), isEmpty);
      expect(parseCouponRecords('   '), isEmpty);
    });

    test('按钮文案不算说明', () {
      const text = '2026-12-03 19:09:31ABCD1234EFGH5678 关闭 返回';

      final records = parseCouponRecords(text);

      expect(records, hasLength(1));
      expect(records.single.note, isEmpty);
    });
  });

  group('展示', () {
    late String? clipboard;

    setUp(() {
      clipboard = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String;
          return null;
        }
        return null;
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    testWidgets('卡密、时间分开显示，复制按钮写进剪贴板', (tester) async {
      const code = 'Z4BQDVH9P7TSOO1IOQE3BYZ294XTMIUT';
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: EdgeInsets.all(24),
              child: MallCouponView(
                text: '2026-12-03 19:09:31Z4BQDVH9P7TSOO1IOQE3BY\n'
                    'Z294XTMIUT 卡密兑换时间',
              ),
            ),
          ),
        ),
      );

      expect(find.text('卡密'), findsOneWidget);
      // 卡密用 SelectableText 渲染，方便长按选中。
      final selectable = tester.widget<SelectableText>(find.byType(SelectableText));
      expect(selectable.data, code);
      expect(find.text('2026-12-03 19:09:31'), findsOneWidget);
      // 表头「卡密兑换时间」变成时间行的标签，不再混在正文里。
      expect(find.text('兑换时间'), findsOneWidget);

      await tester.tap(find.text('复制'));
      await tester.pump();

      expect(clipboard, code);
      expect(find.text('已复制'), findsOneWidget);
    });

    testWidgets('空内容给一句说明，而不是空白卡片', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: MallCouponView(text: ''))),
      );

      expect(find.textContaining('暂未兑换'), findsOneWidget);
      expect(find.text('复制'), findsNothing);
    });
  });
}
