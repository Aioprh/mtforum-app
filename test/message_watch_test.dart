import 'package:flutter_test/flutter_test.dart';
import 'package:mt_forum/data/forum_repository.dart';
import 'package:mt_forum/data/models.dart';
import 'package:mt_forum/services/message_watch.dart';

PmConversation pm(
  int uid,
  String name,
  String preview, {
  bool unread = true,
}) {
  return PmConversation(uid: uid, name: name, preview: preview, unread: unread);
}

void main() {
  group('diffWatchState', () {
    test('首次建基线：只记录未读，不弹通知', () {
      final diff = diffWatchState(
        seenPm: const {},
        conversations: [
          pm(1, '小明', '在吗'),
          pm(2, '小红', '看下这个'),
        ],
        noticeUnread: 2,
        seenNoticeUnread: 0,
        primed: false,
      );
      expect(diff.notices, isEmpty);
      expect(diff.unread, 4);
      expect(diff.seenPm[1], '在吗');
      expect(diff.seenNoticeUnread, 2);
    });

    test('新私信提醒一次，同一摘要不重复弹', () {
      final first = diffWatchState(
        seenPm: const {},
        conversations: [pm(7, '阿三', '你好')],
        noticeUnread: 0,
        seenNoticeUnread: 0,
        primed: false,
      );

      final second = diffWatchState(
        seenPm: first.seenPm,
        conversations: [pm(7, '阿三', '你好')],
        noticeUnread: 0,
        seenNoticeUnread: first.seenNoticeUnread,
      );
      expect(second.notices, isEmpty);

      final third = diffWatchState(
        seenPm: second.seenPm,
        conversations: [pm(7, '阿三', '再问一句')],
        noticeUnread: 0,
        seenNoticeUnread: second.seenNoticeUnread,
      );
      expect(third.notices, hasLength(1));
      expect(third.notices.first.title, '阿三 发来私信');
      expect(third.notices.first.body, '再问一句');
      expect(third.notices.first.id, 100007);
      expect(MessageWatch.decodeRoute(third.notices.first.route), {
        'type': 'pm',
        'uid': 7,
        'name': '阿三',
      });
    });

    test('已读会话移出快照，再来消息会重新提醒', () {
      final seen = diffWatchState(
        seenPm: const {},
        conversations: [pm(9, '老王', '第一条')],
        noticeUnread: 0,
        seenNoticeUnread: 0,
        primed: false,
      );

      // 用户读完了，列表里这条不再未读。
      final read = diffWatchState(
        seenPm: seen.seenPm,
        conversations: [pm(9, '老王', '第一条', unread: false)],
        noticeUnread: 0,
        seenNoticeUnread: seen.seenNoticeUnread,
      );
      expect(read.seenPm, isEmpty);
      expect(read.unread, 0);

      final again = diffWatchState(
        seenPm: read.seenPm,
        conversations: [pm(9, '老王', '又来了')],
        noticeUnread: 0,
        seenNoticeUnread: read.seenNoticeUnread,
      );
      expect(again.notices, hasLength(1));
    });

    test('提醒计数增加才弹，提示新增条数', () {
      final diff = diffWatchState(
        seenPm: const {},
        conversations: const [],
        noticeUnread: 3,
        seenNoticeUnread: 1,
      );
      expect(diff.notices, hasLength(1));
      final notice = diff.notices.single;
      expect(notice.id, 990001);
      expect(notice.title, '收到 2 条新提醒');
      expect(MessageWatch.decodeRoute(notice.route), {'type': 'notices'});
    });

    test('提醒计数不变不弹；清零后再次增加会重新提醒', () {
      final steady = diffWatchState(
        seenPm: const {},
        conversations: const [],
        noticeUnread: 3,
        seenNoticeUnread: 3,
      );
      expect(steady.notices, isEmpty);

      // 用户在提醒页读完，计数归零。
      final cleared = diffWatchState(
        seenPm: steady.seenPm,
        conversations: const [],
        noticeUnread: 0,
        seenNoticeUnread: steady.seenNoticeUnread,
      );
      expect(cleared.notices, isEmpty);
      expect(cleared.unread, 0);

      final again = diffWatchState(
        seenPm: cleared.seenPm,
        conversations: const [],
        noticeUnread: 1,
        seenNoticeUnread: cleared.seenNoticeUnread,
      );
      expect(again.notices.single.title, '收到 1 条新提醒');
    });

    test('角标是未读会话与未读提醒之和', () {
      final diff = diffWatchState(
        seenPm: const {},
        conversations: [
          pm(1, '甲', '一'),
          pm(2, '乙', '二'),
          pm(3, '丙', '三', unread: false),
        ],
        noticeUnread: 4,
        seenNoticeUnread: 0,
        primed: false,
      );
      expect(diff.unread, 6);
    });

    test('空名字回退成坛友', () {
      final diff = diffWatchState(
        seenPm: const {},
        conversations: [pm(5, '', '内容')],
        noticeUnread: 0,
        seenNoticeUnread: 0,
      );
      expect(diff.notices.single.title, '坛友 发来私信');
    });
  });

  group('parseNoticeUnreadCount', () {
    final repo = ForumRepository.instance;

    test('累加各分类导航上的未读小计', () {
      const html = '''
        <ul class="comiis_noticelist">
          <li class="b_b mypost"><a>我的帖子</a></li>
          <li class="b_b interactive"><a><span class="notice_r bg_del f_f">2</span>坛友互动</a></li>
          <li class="b_b system"><a><span class="notice_r bg_del f_f">1</span>系统提醒</a></li>
        </ul>
      ''';
      expect(repo.parseNoticeUnreadCountForTest(html), 3);
    });

    test('没有未读时返回 0', () {
      const html = '<ul><li class="b_b mypost"><a>我的帖子</a></li></ul>';
      expect(repo.parseNoticeUnreadCountForTest(html), 0);
    });

    test('模板没有 b_b 包裹时回退到全页查找', () {
      const html = '<div><span class="notice_r">4</span></div>';
      expect(repo.parseNoticeUnreadCountForTest(html), 4);
    });

    test('按导航分类拆出未读数，供消息中心的分类角标使用', () {
      const html = '''
        <ul class="comiis_noticelist">
          <li class="b_b mypost"><a><span class="notice_r">3</span>我的帖子</a></li>
          <li class="b_b interactive"><a><span class="notice_r">2</span>坛友互动</a></li>
          <li class="b_b system"><a>系统提醒</a></li>
        </ul>
      ''';
      final unread = repo.parseNoticeUnreadForTest(html);
      expect(unread.total, 5);
      expect(unread['mypost'], 3);
      expect(unread['interactive'], 2);
      expect(unread['system'], 0);
    });

    test('没有 class 时按导航文字认分类', () {
      const html = '''
        <ul>
          <li class="b_b"><a><span class="notice_r">1</span>应用提醒</a></li>
          <li class="b_b"><a><span class="notice_r">4</span>我的粉丝</a></li>
        </ul>
      ''';
      final unread = repo.parseNoticeUnreadForTest(html);
      expect(unread.total, 5);
      expect(unread['app'], 1);
      expect(unread['friend'], 4);
    });
  });

  group('decodeRoute', () {
    test('私信与提醒路由都能解析', () {
      expect(MessageWatch.decodeRoute('{"type":"pm","uid":12}'), {
        'type': 'pm',
        'uid': 12,
      });
      expect(MessageWatch.decodeRoute('{"type":"notices"}'), {
        'type': 'notices',
      });
    });

    test('坏数据返回 null', () {
      expect(MessageWatch.decodeRoute('not-json'), isNull);
      expect(MessageWatch.decodeRoute('[1,2]'), isNull);
    });
  });
}
