import 'package:flutter/material.dart';

import '../../data/models.dart';

/// 抢购确认 / 结果摘要：商品名、应付与余额两行、剩余说明（卡密等）。
///
/// 站点提示页原本是一段连续文字，连「确认购买 / 再逛逛」都混在正文里。
/// 这里只保留有信息量的部分，金额单独成行，卡密仍可长按选中复制。
class MallSummaryView extends StatelessWidget {
  const MallSummaryView({super.key, required this.result, this.fallback = ''});

  final MallResult result;

  /// 结果为空时的兜底文案。
  final String fallback;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hasMoney = result.pay.isNotEmpty || result.balance.isNotEmpty;
    // 没有卡密等细节时，用一句兜底说明撑住对话框，别只剩一个商品名。
    final note = result.note.isNotEmpty ? result.note : fallback;
    if (result.product.isEmpty && !hasMoney && note.isEmpty) {
      return Text(fallback.isEmpty ? '抢购完成' : fallback);
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (result.product.isNotEmpty)
          Text(
            result.product,
            style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, height: 1.4),
          ),
        if (hasMoney) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Column(
              children: [
                if (result.pay.isNotEmpty) _row(scheme, '应付', result.pay, emphasize: true),
                if (result.pay.isNotEmpty && result.balance.isNotEmpty)
                  Divider(height: 1, color: scheme.outlineVariant.withValues(alpha: 0.5)),
                if (result.balance.isNotEmpty) _row(scheme, '余额', result.balance),
              ],
            ),
          ),
        ],
        if (note.isNotEmpty) ...[
          const SizedBox(height: 12),
          SelectableText(
            note,
            style: TextStyle(fontSize: 13, height: 1.65, color: scheme.onSurfaceVariant),
          ),
        ],
      ],
    );
  }

  Widget _row(ColorScheme scheme, String label, String value, {bool emphasize = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 11),
      child: Row(
        children: [
          Text(label, style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: emphasize ? 15 : 14,
                fontWeight: emphasize ? FontWeight.w800 : FontWeight.w600,
                color: emphasize ? scheme.primary : scheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
