import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/http_session.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../widgets/site_form_dialog.dart';
import '../widgets/smart_image.dart';
import '../widgets/glass_app_bar.dart';
import '../widgets/state_views.dart';
import 'login_page.dart';
import '../navigation/app_routes.dart';
import '../widgets/glass_dialog.dart';
import '../widgets/mall_coupon_view.dart';
import '../widgets/mall_summary.dart';

/// 积分商城商品详情（原生，不跳浏览器）。
class MallProductPage extends StatefulWidget {
  const MallProductPage({super.key, required this.tid});

  final int tid;

  @override
  State<MallProductPage> createState() => _MallProductPageState();
}

class _MallProductPageState extends State<MallProductPage> {
  MallProduct? _product;
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final product = await AppState.instance.repo.fetchMallProduct(widget.tid);
      if (!mounted) return;
      setState(() {
        _product = product;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e is SiteException ? e.message : '加载失败，请稍后重试';
      });
    }
  }

  Future<void> _buy() async {
    final product = _product;
    if (product == null || product.buyHref.isEmpty || _busy) return;
    if (!AppState.instance.isLoggedIn) {
      final ok = await Navigator.of(context).push<bool>(
        noSwipeRoute(builder: (_) => const LoginPage()),
      );
      if (ok == true) await _buy();
      return;
    }
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    final repo = AppState.instance.repo;
    try {
      // 站点把「抢购」做成确认页：先取回来，看清应付多少、余额多少再决定。
      final checkout = await repo.fetchMallCheckout(
        product.buyHref,
        tid: product.tid,
        formhash: product.formhash,
      );
      if (!mounted) return;
      // 等用户确认的时候不转圈，否则看起来像卡住了。
      setState(() => _busy = false);

      // 页面本身就是结果（卡密、余额不足、已售罄），没有可提交的东西。
      if (checkout.isResult) {
        await _showResult(checkout.preview);
        await _load();
        return;
      }

      // 确认页上的金额信息留着，结果弹窗里一起展示。
      final contextText = checkout.preview;

      String result;
      if (checkout.isForm) {
        final values = await showSiteFormDialog(
          context,
          title: '确认抢购',
          fields: checkout.fields,
          description: checkout.preview,
          confirmText: '确认抢购',
        );
        if (values == null || !mounted) return;
        setState(() => _busy = true);
        result = await repo.submitMallCheckout(checkout, values: values);
      } else {
        final confirmed = await _confirmCheckout(checkout);
        if (confirmed != true || !mounted) return;
        setState(() => _busy = true);
        result = await repo.submitMallCheckout(checkout);
      }
      if (!mounted) return;
      // 弹窗弹出来时底部不该还在转圈，否则看起来像订单没提交完。
      setState(() => _busy = false);
      await _showResult(result, contextText: contextText);
      await _load();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e is SiteException ? e.message : '抢购失败，请稍后重试')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 链接式确认页：商品、应付、余额摆清楚，再让人点「确认购买」。
  Future<bool?> _confirmCheckout(MallCheckout checkout) {
    final result = MallResult.fromText(
      checkout.preview,
      productTitle: _product?.title ?? '',
    );
    return showGlassDialog<bool>(
      context: context,
      builder: (dialogContext) => GlassDialog(
        title: const Text('确认抢购'),
        content: MallSummaryView(result: result),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('再想想')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('确认购买')),
        ],
      ),
    );
  }

  Future<void> _showResult(String text, {String contextText = ''}) async {
    if (!mounted) return;
    final product = _product;
    // 结果往往只有一句「兑换成功」，把确认页的应付 / 余额并进来才看得懂。
    final combined = [contextText, text].where((line) => line.trim().isNotEmpty).join('\n');
    final result = MallResult.fromText(combined, productTitle: product?.title ?? '');
    final scheme = Theme.of(context).colorScheme;
    final canCheckStatus = product != null && product.statusHref.isNotEmpty;
    await showGlassDialog<void>(
      context: context,
      builder: (dialogContext) => GlassDialog(
        title: Row(
          children: [
            Icon(
              result.failed
                  ? Icons.error_outline_rounded
                  : result.succeeded
                      ? Icons.check_circle_rounded
                      : Icons.receipt_long_rounded,
              size: 20,
              color: result.failed
                  ? scheme.error
                  : result.succeeded
                      ? scheme.primary
                      : scheme.onSurfaceVariant,
            ),
            const SizedBox(width: 7),
            Expanded(child: Text(result.title)),
          ],
        ),
        content: MallSummaryView(result: result, fallback: '抢购完成，请查看卡密状态确认。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('关闭')),
          if (canCheckStatus)
            FilledButton(
              onPressed: () {
                Navigator.pop(dialogContext);
                _showStatus();
              },
              child: const Text('查看卡密'),
            ),
        ],
      ),
    );
  }

  Future<void> _showStatus() async {
    final product = _product;
    if (product == null || product.statusHref.isEmpty || _busy) return;
    if (!AppState.instance.isLoggedIn) {
      final ok = await Navigator.of(context).push<bool>(
        noSwipeRoute(builder: (_) => const LoginPage()),
      );
      if (ok != true) return;
    }
    if (!mounted) return;
    final scheme = Theme.of(context).colorScheme;
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final text = await AppState.instance.repo.fetchPluginText(product.statusHref);
      if (!mounted) return;
      // 内容和弹窗一起出现，底部按钮不该一直转圈。
      setState(() => _busy = false);
      await showGlassDialog<void>(
        context: context,
        builder: (dialogContext) => GlassDialog(
          title: Row(
            children: [
              Icon(Icons.confirmation_number_outlined, size: 20, color: scheme.primary),
              const SizedBox(width: 7),
              const Expanded(child: Text('卡密状态')),
            ],
          ),
          content: SingleChildScrollView(child: MallCouponView(text: text)),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('完成'),
            ),
          ],
        ),
      );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e is SiteException ? e.message : '查询失败，请稍后重试')));
    } finally {
      if (mounted && _busy) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final product = _product;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: GlassAppBar(
        title: Text(product?.title ?? '商品详情', maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: _loading
            ? SkeletonView(kind: SkeletonKind.card, topInset: glassTopInset(context))
            : _error != null
                ? ErrorView(message: _error!, onRetry: _load)
                : RefreshIndicator(
                    onRefresh: _load,
                    child: ListView(
                      physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
                      padding: glassPagePadding(context, top: 12, bottom: 20),
                      children: [
                        if (product!.image.isNotEmpty)
                          Container(
                            decoration: BoxDecoration(
                              // 商品图多是白底：用最亮的表面色托住，别让灰底把图片衬脏。
                              color: scheme.surfaceContainerLowest,
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(
                                color: scheme.outlineVariant.withValues(alpha: 0.5),
                              ),
                            ),
                            padding: const EdgeInsets.all(10),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: AspectRatio(
                                aspectRatio: 16 / 10,
                                child: SmartImage(url: product.image, fit: BoxFit.contain),
                              ),
                            ),
                          ),
                        const SizedBox(height: 14),
                        Text(
                          product.title,
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800, height: 1.4),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            if (product.price.isNotEmpty)
                              Text(
                                product.price,
                                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: scheme.primary),
                              ),
                            const SizedBox(width: 10),
                            if (product.marketPrice.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 2),
                                child: Text(
                                  product.marketPrice,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: scheme.outline,
                                    decoration: TextDecoration.lineThrough,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            if (product.stock.isNotEmpty) _chip(scheme, product.stock),
                            if (product.sold.isNotEmpty) _chip(scheme, product.sold),
                            if (product.views.isNotEmpty) _chip(scheme, '浏览 ${product.views}'),
                          ],
                        ),
                        if (product.startAt != null || product.endAt != null) ...[
                          const SizedBox(height: 12),
                          _CountdownLine(start: product.startAt, end: product.endAt),
                        ],
                        if (product.warning.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                            decoration: BoxDecoration(
                              color: scheme.errorContainer.withValues(alpha: 0.35),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              product.warning,
                              style: TextStyle(fontSize: 11.5, height: 1.5, color: scheme.onSurfaceVariant),
                            ),
                          ),
                        ],
                        const SizedBox(height: 20),
                        Row(
                          children: [
                            const Text('兑换记录', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
                            const SizedBox(width: 8),
                            Text('最近 ${product.records.length} 条', style: TextStyle(fontSize: 11, color: scheme.outline)),
                          ],
                        ),
                        const SizedBox(height: 10),
                        if (product.records.isEmpty)
                          const EmptyView(text: '还没有人兑换该商品', icon: Icons.receipt_long_outlined)
                        else
                          // 记录合成一张卡：独立小方块一行一个，看着像散落的标签。
                          Container(
                            decoration: BoxDecoration(
                              color: scheme.surfaceContainerHighest.withValues(alpha: 0.32),
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: scheme.outlineVariant.withValues(alpha: 0.35),
                              ),
                            ),
                            child: Column(
                              children: [
                                for (var i = 0; i < product.records.length; i++) ...[
                                  if (i > 0)
                                    Divider(
                                      height: 1,
                                      indent: 12,
                                      endIndent: 12,
                                      color: scheme.outlineVariant.withValues(alpha: 0.45),
                                    ),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            product.records[i].title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                        if (product.records[i].subtitle.isNotEmpty) ...[
                                          const SizedBox(width: 8),
                                          Text(
                                            product.records[i].subtitle,
                                            style: TextStyle(
                                              fontSize: 11,
                                              color: scheme.outline,
                                              fontFeatures: const [FontFeature.tabularFigures()],
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
      ),
      bottomNavigationBar: product == null ? null : _bottomBar(context, product),
    );
  }

  /// 底部操作栏：左边卡密、右边抢购。
  ///
  /// 「查看卡密状态」六个字塞进三分之一宽度会折成两行，按钮被撑高；换成
  /// 「卡密状态」并锁住单行，再把底栏做成实底 + 顶部分隔线，别让按钮浮在
  /// 滚动内容上。
  Widget _bottomBar(BuildContext context, MallProduct product) {
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surface,
        border: Border(
          top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.45)),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          child: Row(
            children: [
              if (product.statusHref.isNotEmpty) ...[
                Expanded(
                  child: OutlinedButton(
                    onPressed: _busy ? null : _showStatus,
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 46),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      textStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                    ),
                    child: const Text('卡密状态', maxLines: 1, softWrap: false),
                  ),
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                flex: 2,
                child: FilledButton.icon(
                  onPressed: _busy || product.buyHref.isEmpty ? null : _buy,
                  style: FilledButton.styleFrom(minimumSize: const Size(0, 46)),
                  icon: _busy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.shopping_cart_checkout_rounded, size: 18),
                  label: Text(product.buyHref.isEmpty ? '暂不可抢购' : '立即抢购'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _chip(ColorScheme scheme, String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(text, style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
    );
  }
}

/// 剩余时间：站点只输出 00 天占位，这里按开始 / 结束时间实时计算。
class _CountdownLine extends StatefulWidget {
  const _CountdownLine({this.start, this.end});

  final DateTime? start;
  final DateTime? end;

  @override
  State<_CountdownLine> createState() => _CountdownLineState();
}

class _CountdownLineState extends State<_CountdownLine> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  String _two(int value) => value.toString().padLeft(2, '0');

  String get _text {
    final now = DateTime.now();
    final start = widget.start;
    final end = widget.end;
    if (start != null && now.isBefore(start)) {
      return '${start.month}月${start.day}日 ${_two(start.hour)}:${_two(start.minute)} 开抢';
    }
    if (end == null) return '';
    final left = end.difference(now);
    if (left.isNegative) {
      return '已结束 ${end.year}/${end.month}/${end.day} ${_two(end.hour)}:${_two(end.minute)}';
    }
    return '剩余时间 ${left.inDays}天${_two(left.inHours % 24)}小时'
        '${_two(left.inMinutes % 60)}分${_two(left.inSeconds % 60)}秒';
  }

  @override
  Widget build(BuildContext context) {
    final text = _text;
    if (text.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(Icons.timer_outlined, size: 16, color: scheme.primary),
        const SizedBox(width: 6),
        Text(text, style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
      ],
    );
  }
}
