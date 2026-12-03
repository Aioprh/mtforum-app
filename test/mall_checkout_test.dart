import 'package:flutter_test/flutter_test.dart';
import 'package:mt_forum/core/http_session.dart';
import 'package:mt_forum/data/forum_repository.dart';
import 'package:mt_forum/data/models.dart';

/// 积分商城抢购流程的解析回归测试。
///
/// 线上问题：keke_integralmall 把确认页做成一个「确认购买」链接而不是表单，
/// 旧逻辑只找 `<form>`，找不到就当结果页弹出来，于是用户看到的是
/// 「抢购结果：本次购买应付 200 金币 …… 确认购买 再逛逛」，还只有关闭按钮。
void main() {
  final repo = ForumRepository.instance;

  group('确认页', () {
    test('识别「确认购买」GET 链接，而不是当成结果页', () {
      const html = '''
<div class="comiis_bodybox">
  <p>MT管理器月费卡密（第六十八期）</p>
  <p>本次购买应付 200 金币</p>
  <p>当前账户余额：2476 金币</p>
  <p>
    <a href="plugin.php?id=keke_integralmall&amp;op=buy&amp;formhash=abc123&amp;mobile=2">确认购买</a>
    <a href="plugin.php?id=keke_integralmall&amp;mobile=2">再逛逛</a>
  </p>
</div>''';

      final checkout = repo.parseMallCheckout(
        html,
        href: 'https://bbs.binmt.cc/plugin.php?id=keke_integralmall&op=view&tid=68',
      );

      expect(checkout.isLink, isTrue);
      expect(checkout.action, contains('op=buy'));
      expect(checkout.action, contains('formhash=abc123'));
      // 按钮文案不属于正文，不能混进摘要里。
      expect(checkout.preview, isNot(contains('确认购买')));
      expect(checkout.preview, isNot(contains('再逛逛')));
      expect(checkout.preview, contains('本次购买应付 200 金币'));
    });

    test('show_win 确认弹窗走 ac=xd AJAX 下单', () {
      const html = '''
<div class="comiis_bodybox">
  <p>MT管理器月费卡密（第六十八期）</p>
  <p>本次购买应付 200 金币</p>
  <p>当前账户余额：2476 金币</p>
  <div class="btn"><a href="javascript:;">确认购买</a>
    <a href="plugin.php?id=keke_integralmall">再逛逛</a></div>
</div>''';

      final checkout = repo.parseMallCheckout(
        html,
        href: 'https://bbs.binmt.cc/plugin.php?id=keke_integralmall:show_win'
            '&tid=68&ac=xd&formhash=abc12345&mobile=2',
      );

      expect(checkout.isAjax, isTrue);
      expect(checkout.tid, 68);
      expect(checkout.formhash, 'abc12345');
      expect(checkout.action, contains('show_win'));
      expect(checkout.preview, isNot(contains('确认购买')));
    });

    test('确认弹窗缺 formhash 时用详情页的补上', () {
      const html = '''
<div class="comiis_bodybox">
  <p>本次购买应付 30 金币</p>
  <p>确认购买</p>
</div>''';

      final checkout = repo.parseMallCheckout(
        html,
        href: 'https://bbs.binmt.cc/plugin.php?id=keke_integralmall:show_win&tid=30&ac=xd&mobile=2',
        fallbackFormhash: 'ff00ee11',
        fallbackTid: 30,
      );

      expect(checkout.isAjax, isTrue);
      expect(checkout.formhash, 'ff00ee11');
    });

    test('onclick 跳转的确认按钮也能取出地址', () {
      const html = '''
<div id="ct">
  <p>本次购买应付 30 金币</p>
  <button onclick="location.href='plugin.php?id=keke_integralmall&amp;op=buy&amp;formhash=xyz'">确认兑换</button>
</div>''';

      final checkout = repo.parseMallCheckout(html, href: 'https://bbs.binmt.cc/x.php');
      expect(checkout.isLink, isTrue);
      expect(checkout.action, contains('formhash=xyz'));
    });

    test('带 formhash 的表单仍按 POST 处理', () {
      const html = '''
<div class="comiis_bodybox">
  <p>本次购买应付 200 金币</p>
  <form action="plugin.php?id=keke_integralmall&amp;op=buy" method="post">
    <input type="hidden" name="formhash" value="f00d" />
    <input type="hidden" name="tid" value="68" />
    <input type="text" name="note" placeholder="备注" />
    <button type="submit">确认购买</button>
  </form>
</div>''';

      final checkout = repo.parseMallCheckout(html, href: 'https://bbs.binmt.cc/x.php');
      expect(checkout.isForm, isTrue);
      expect(checkout.isLink, isFalse);
      expect(checkout.formhash, 'f00d');
      expect(checkout.fields.map((field) => field.name), contains('note'));
    });
  });

  test('没有表单也没有确认链接时才是结果页', () {
    const html = '''
<div class="comiis_bodybox">
  <p>卡密：MT-1234-5678-9012</p>
  <p>请到「查看卡密状态」复制</p>
</div>''';

    final checkout = repo.parseMallCheckout(html, href: 'https://bbs.binmt.cc/x.php');
    expect(checkout.isResult, isTrue);
    expect(checkout.preview, contains('MT-1234-5678-9012'));
  });

  group('下单响应', () {
    test('err=0 取出站点提示', () {
      expect(repo.mallAjaxMessage('{"err":0,"msg":"兑换成功","url":""}'), '兑换成功');
      expect(repo.mallAjaxMessage('{"err":0,"msg":""}'), '抢购成功');
      expect(repo.mallAjaxMessage(''), '抢购成功');
    });

    test('err!=0 抛站点提示', () {
      expect(
        () => repo.mallAjaxMessage('{"err":1,"msg":"您的金币不足"}'),
        throwsA(isA<SiteException>().having((e) => e.message, 'message', '您的金币不足')),
      );
      expect(
        () => repo.mallAjaxMessage('{"err":1,"msg":""}'),
        throwsA(isA<SiteException>()),
      );
    });
  });

  group('结果摘要', () {
    test('截图里的确认页文本能被拆成商品、应付、余额', () {
      const text = 'MT管理器月费卡密（第六十八期）\n'
          '本次购买应付 200 金币\n'
          '当前账户余额：2476 金币\n'
          '确认购买\n'
          '再逛逛';

      final result = MallResult.fromText(
        text,
        productTitle: 'MT管理器月费卡密（第六十八期）',
      );

      expect(result.product, 'MT管理器月费卡密（第六十八期）');
      expect(result.pay, '200 金币');
      expect(result.balance, '2476 金币');
      expect(result.note, isEmpty);
      expect(result.succeeded, isFalse);
      expect(result.failed, isFalse);
      expect(result.title, '抢购结果');
    });

    test('成功页保留卡密，导航词不残留', () {
      const text = '抢购成功\n'
          'MT管理器月费卡密（第六十八期）\n'
          '卡密：ABCD-EFGH-IJKL\n'
          '查看卡密状态\n'
          '再逛逛';

      final result = MallResult.fromText(text);

      expect(result.succeeded, isTrue);
      expect(result.title, '抢购成功');
      expect(result.note, contains('卡密：ABCD-EFGH-IJKL'));
      expect(result.note, isNot(contains('抢购成功')));
      expect(result.note, isNot(contains('查看卡密状态')));
      expect(result.note, isNot(contains('再逛逛')));
    });

    test('余额不足给出失败结论', () {
      const text = '积分不足\n本次购买应付 200 金币\n当前账户余额：120 金币\n返回';
      final result = MallResult.fromText(text);

      expect(result.failed, isTrue);
      expect(result.title, '余额不足');
      expect(result.pay, '200 金币');
      expect(result.balance, '120 金币');
    });

    test('整段挤成一行也能提取金额', () {
      const text = '本次购买应付 200 金币 当前账户余额：2476 金币';
      final result = MallResult.fromText(text);

      expect(result.pay, '200 金币');
      expect(result.balance, '2476 金币');
    });

    test('空文本走兜底，不崩', () {
      final result = MallResult.fromText('');
      expect(result.raw, isEmpty);
      expect(result.title, '抢购结果');
      expect(result.note, isEmpty);
    });
  });
}
