import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/models.dart';

/// 一条卡密记录：卡密本体、兑换时间，以及站点附带的说明。
class MallCouponRecord {
  const MallCouponRecord({required this.code, this.time = '', this.note = ''});

  final String code;
  final String time;
  final String note;

  bool get hasTime => time.isNotEmpty;
}

/// 把「卡密状态」页的纯文本拆成一条条记录。
///
/// 站点把卡密、时间、表头全挤在同一段文字里，原始输出长这样：
///
/// ```
/// 2026-12-03 19:09:31Z4BQDVH9P7TSOO1IOQE3BY
/// Z294XTMIUT 卡密兑换时间
/// ```
///
/// 不拆开的话，弹窗里就是一大坨，用户分不清哪一串才是卡密、哪一段是时间。
/// 时间戳是唯一可靠的记录边界：一条记录要么是「时间 + 卡密」，要么是
/// 「卡密 + 时间」，按时间切段再把每段里的长串字母数字拼成卡密即可。
List<MallCouponRecord> parseCouponRecords(String text) {
  final source = text.replaceAll('\r', '').trim();
  if (source.isEmpty) return const <MallCouponRecord>[];

  final timePattern = RegExp(r'(\d{4}-\d{2}-\d{2})[ T](\d{2}:\d{2}(?::\d{2})?)');
  final matches = timePattern.allMatches(source).toList();
  if (matches.isEmpty) {
    // 没有时间戳：整页可能就是一串卡密，也可能只是一句「还没有兑换」。
    final (code, note) = _splitBody(source);
    if (code.isEmpty) return const <MallCouponRecord>[];
    return [MallCouponRecord(code: code, note: note)];
  }

  // 第一个时间戳之前可能挂着表头（「卡密兑换时间」），别丢。
  final prefixNote = _splitBody(source.substring(0, matches.first.start)).$2;
  final records = <MallCouponRecord>[];
  for (var i = 0; i < matches.length; i++) {
    final match = matches[i];
    final end = i + 1 < matches.length ? matches[i + 1].start : source.length;
    final (code, bodyNote) = _splitBody(source.substring(match.end, end));
    var note = bodyNote;
    if (i == 0 && prefixNote.isNotEmpty && !note.contains(prefixNote)) {
      note = note.isEmpty ? prefixNote : '$prefixNote $note';
    }
    // 没有卡密、也没有说明，说明这个时间戳只是页面上的一句提示，跳过。
    if (code.isEmpty && note.isEmpty) continue;
    records.add(
      MallCouponRecord(
        code: code,
        time: '${match.group(1)} ${match.group(2)}',
        note: note,
      ),
    );
  }
  return records;
}

/// 把一段文字拆成「长串字母数字」与「其余说明」。
(String, String) _splitBody(String body) {
  final code = StringBuffer();
  final notes = <String>[];
  for (final token in body.split(RegExp(r'[\s\u3000]+'))) {
    final value = token.trim();
    if (value.isEmpty) continue;
    if (RegExp(r'^[A-Za-z0-9+/=_\-]{6,}$').hasMatch(value)) {
      code.write(value);
      continue;
    }
    // 纯标点、纯分隔符（表格拼接留下的「·」）没有信息量。
    if (!RegExp(r'[\u4e00-\u9fa5A-Za-z]').hasMatch(value)) continue;
    if (MallResult.isNavigationWord(value)) continue;
    if (!notes.contains(value)) notes.add(value);
  }
  return (code.toString(), notes.join(' '));
}

/// 卡密状态：一张张卡片展示卡密、兑换时间与复制按钮。
class MallCouponView extends StatefulWidget {
  const MallCouponView({super.key, required this.text});

  /// 站点返回的卡密页正文。
  final String text;

  @override
  State<MallCouponView> createState() => _MallCouponViewState();
}

class _MallCouponViewState extends State<MallCouponView> {
  int? _copied;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _copy(int index, String code) async {
    await Clipboard.setData(ClipboardData(text: code));
    if (!mounted) return;
    setState(() => _copied = index);
    _timer?.cancel();
    _timer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = null);
    });
  }

  @override
  Widget build(BuildContext context) {
    final records = parseCouponRecords(widget.text);
    if (records.isEmpty) return _empty(context);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < records.length; i++) ...[
          if (i > 0) const SizedBox(height: 10),
          _card(context, i, records[i]),
        ],
        if (records.length > 1) ...[
          const SizedBox(height: 10),
          Text(
            '共 ${records.length} 条',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 11.5, color: Theme.of(context).colorScheme.outline),
          ),
        ],
      ],
    );
  }

  Widget _empty(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = widget.text.trim();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.confirmation_number_outlined, size: 34, color: scheme.outline),
          const SizedBox(height: 10),
          Text(
            text.isEmpty ? '暂未兑换，抢购成功后卡密会显示在这里' : text,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, height: 1.6, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _card(BuildContext context, int index, MallCouponRecord record) {
    final scheme = Theme.of(context).colorScheme;
    final note = record.note;
    // 「卡密兑换时间」只是表头，卡密与时间都已单独展示，别再重复一遍。
    final extraNote = note
        .replaceAll('卡密', '')
        .replaceAll(RegExp(r'(兑换)?时间'), '')
        .trim();

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 8, 8, 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.key_rounded, size: 14, color: scheme.primary),
              const SizedBox(width: 6),
              Text(
                '卡密',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.6,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              if (record.code.isNotEmpty) _copyButton(context, index, record.code),
            ],
          ),
          if (record.code.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 6, bottom: 2),
              child: SelectableText(
                record.code,
                style: TextStyle(
                  fontSize: 14.5,
                  height: 1.55,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.9,
                  color: scheme.onSurface,
                  fontFamily: 'monospace',
                  fontFamilyFallback: const ['Menlo', 'Courier New'],
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          if (record.hasTime) ...[
            const SizedBox(height: 8),
            Divider(height: 1, color: scheme.outlineVariant.withValues(alpha: 0.45)),
            const SizedBox(height: 9),
            Row(
              children: [
                Text(
                  _timeLabel(note),
                  style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
                ),
                const Spacer(),
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Text(
                    record.time,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (extraNote.isNotEmpty) ...[
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Text(
                extraNote,
                style: TextStyle(fontSize: 11.5, height: 1.5, color: scheme.outline),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// 站点把「兑换时间」写在卡密后面，拿来当时间行的标签正合适。
  String _timeLabel(String note) {
    if (!note.contains('时间')) return '兑换时间';
    final label = note.replaceAll('卡密', '').trim();
    return label.isEmpty ? '兑换时间' : label;
  }

  Widget _copyButton(BuildContext context, int index, String code) {
    final scheme = Theme.of(context).colorScheme;
    final copied = _copied == index;
    final color = copied ? scheme.primary : scheme.onSurfaceVariant;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => _copy(index, code),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(copied ? Icons.check_rounded : Icons.copy_rounded, size: 14, color: color),
              const SizedBox(width: 4),
              Text(
                copied ? '已复制' : '复制',
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: color),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
