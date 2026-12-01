import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 底栏的一项。
class AppNavItem {
  const AppNavItem({
    required this.icon,
    required this.selectedIcon,
    required this.label,
    this.badge,
    this.badgeCount,
  });

  final IconData icon;
  final IconData selectedIcon;
  final String label;

  /// 角标的变化通知源；为空表示这一项没有角标。
  final Listenable? badge;

  /// 读取当前未读数，配合 [badge] 使用。
  final int Function()? badgeCount;
}

/// 主框架底栏。
///
/// [floating] 为 true 时是悬浮液态玻璃胶囊：选中态是一块会在各项之间滑动的
/// 指示块，图标轻微放大、按下回弹；为 false 时退回 Material 3 的
/// [NavigationBar]，两套共用同一份 [items]，不会出现两处文案不一致。
class AppBottomNav extends StatelessWidget {
  const AppBottomNav({
    super.key,
    required this.items,
    required this.currentIndex,
    required this.onSelected,
    this.floating = false,
    this.glassOpacity = 0.25,
    this.glassBlur = 30,
  });

  final List<AppNavItem> items;
  final int currentIndex;
  final ValueChanged<int> onSelected;
  final bool floating;
  final double glassOpacity;
  final double glassBlur;

  /// 胶囊内容区高度。外面再加 1.2 × 2 描边占位、SafeArea 的 minimum 10，
  /// 合起来就是各页面列表末尾要补的高度（见 floatingNavSpace）。
  static const double capsuleContentHeight = 64;
  static const double _radius = 32;
  static const double _edge = 1.2;

  void _select(int index) {
    if (index != currentIndex) HapticFeedback.selectionClick();
    onSelected(index);
  }

  @override
  Widget build(BuildContext context) {
    return floating ? _buildFloating(context) : _buildMaterial(context);
  }

  // ---------------------------------------------------------------- Material

  Widget _buildMaterial(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return NavigationBarTheme(
      data: NavigationBarThemeData(
        height: 68,
        elevation: 0,
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        indicatorColor: scheme.primary.withValues(alpha: 0.12),
        indicatorShape: const StadiumBorder(),
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => TextStyle(
            fontSize: 11.5,
            letterSpacing: 0.2,
            fontWeight: states.contains(WidgetState.selected)
                ? FontWeight.w700
                : FontWeight.w500,
            color: states.contains(WidgetState.selected)
                ? scheme.primary
                : scheme.onSurfaceVariant,
          ),
        ),
        iconTheme: WidgetStateProperty.resolveWith(
          (states) => IconThemeData(
            size: 24,
            color: states.contains(WidgetState.selected)
                ? scheme.primary
                : scheme.onSurfaceVariant,
          ),
        ),
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(
              color: scheme.outlineVariant.withValues(alpha: 0.45),
              width: 0.6,
            ),
          ),
        ),
        child: NavigationBar(
          selectedIndex: currentIndex,
          onDestinationSelected: _select,
          destinations: [
            for (final item in items)
              NavigationDestination(
                icon: _NavBadge(item: item, child: Icon(item.icon)),
                selectedIcon: _NavBadge(
                  item: item,
                  child: Icon(item.selectedIcon),
                ),
                label: item.label,
              ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------- Floating

  Widget _buildFloating(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: CustomPaint(
        // 投影只画在胶囊外面：玻璃是半透明的，画在底下会从玻璃里透出来，
        // 胶囊下半截就像压了一圈灰边。
        painter: _OuterShadowPainter(
          radius: _radius,
          color: Colors.black.withValues(alpha: isDark ? 0.34 : 0.10),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(_radius),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: glassBlur, sigmaY: glassBlur),
            child: Container(
              // 描边画在 foregroundDecoration 上，叠在指示块和按压反馈之上，
              // 整条边始终连续；内边距把描边占的位置还回来。
              padding: const EdgeInsets.all(_edge),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(_radius),
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: isDark
                      ? [
                          const Color(0xFF2E3742)
                              .withValues(alpha: glassOpacity),
                          const Color(0xFF161B23)
                              .withValues(alpha: glassOpacity * 0.7),
                        ]
                      : [
                          Colors.white.withValues(alpha: glassOpacity),
                          const Color(0xFFF3F6FA)
                              .withValues(alpha: glassOpacity * 0.7),
                        ],
                ),
              ),
              foregroundDecoration: BoxDecoration(
                borderRadius: BorderRadius.circular(_radius),
                border: Border.all(
                  color: (isDark ? Colors.white : scheme.outlineVariant)
                      .withValues(alpha: isDark ? 0.16 : 0.55),
                  width: _edge,
                ),
              ),
              child: SizedBox(
                height: capsuleContentHeight,
                child: LayoutBuilder(
                  builder: (context, constraints) =>
                      _buildTrack(context, constraints.maxWidth),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTrack(BuildContext context, double width) {
    const inset = 6.0;
    final slot = (width - inset * 2) / items.length;
    return Stack(
      children: [
        // 滑动指示块：切换时从旧位置平滑移到新位置，而不是原地闪一下。
        AnimatedPositioned(
          duration: const Duration(milliseconds: 420),
          curve: const Cubic(0.2, 0.9, 0.25, 1.08),
          top: inset,
          bottom: inset,
          left: inset + slot * currentIndex + 3,
          width: slot - 6,
          child: const _GlassIndicator(),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: inset),
          child: Row(
            children: [
              for (var i = 0; i < items.length; i++)
                Expanded(
                  child: _FloatingNavButton(
                    item: items[i],
                    selected: i == currentIndex,
                    onTap: () => _select(i),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 选中态背后那块玻璃指示块。
class _GlassIndicator extends StatelessWidget {
  const _GlassIndicator();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            scheme.primary.withValues(alpha: isDark ? 0.26 : 0.13),
            scheme.primary.withValues(alpha: isDark ? 0.14 : 0.06),
          ],
        ),
        border: Border.all(
          color: scheme.primary.withValues(alpha: isDark ? 0.28 : 0.16),
          width: 0.8,
        ),
      ),
    );
  }
}

/// 悬浮底栏里的一个按钮：按下缩一点，松手回弹；选中时图标略放大并上提。
class _FloatingNavButton extends StatefulWidget {
  const _FloatingNavButton({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final AppNavItem item;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_FloatingNavButton> createState() => _FloatingNavButtonState();
}

class _FloatingNavButtonState extends State<_FloatingNavButton> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed != value) setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final selected = widget.selected;
    final color = selected ? scheme.primary : scheme.onSurfaceVariant;
    const duration = Duration(milliseconds: 260);
    const curve = Curves.easeOutCubic;

    return Semantics(
      button: true,
      selected: selected,
      label: widget.item.label,
      excludeSemantics: true,
      onTap: widget.onTap,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => _setPressed(true),
        onTapCancel: () => _setPressed(false),
        onTapUp: (_) => _setPressed(false),
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _pressed ? 0.9 : 1,
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOut,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AnimatedSlide(
                offset: Offset(0, selected ? -0.04 : 0),
                duration: duration,
                curve: curve,
                child: AnimatedScale(
                  scale: selected ? 1.1 : 1,
                  duration: duration,
                  curve: Curves.easeOutBack,
                  child: _NavBadge(
                    item: widget.item,
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 200),
                      transitionBuilder: (child, animation) => FadeTransition(
                        opacity: animation,
                        child: ScaleTransition(
                          scale: Tween(begin: 0.8, end: 1.0).animate(animation),
                          child: child,
                        ),
                      ),
                      child: Icon(
                        selected ? widget.item.selectedIcon : widget.item.icon,
                        key: ValueKey(selected),
                        size: 23,
                        color: color,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 4),
              AnimatedDefaultTextStyle(
                duration: duration,
                curve: curve,
                style: DefaultTextStyle.of(context).style.copyWith(
                  fontSize: 11,
                  height: 1.15,
                  letterSpacing: 0.2,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: color,
                ),
                child: Text(widget.item.label, maxLines: 1),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 图标右上角的未读角标：数字变化时弹一下，清零时缩回去。
class _NavBadge extends StatelessWidget {
  const _NavBadge({required this.item, required this.child});

  final AppNavItem item;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final source = item.badge;
    final read = item.badgeCount;
    if (source == null || read == null) return child;
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: source,
      builder: (context, _) {
        final count = read();
        final visible = count > 0;
        final text = count > 99 ? '99+' : '$count';
        return Stack(
          clipBehavior: Clip.none,
          children: [
            child,
            Positioned(
              right: -9,
              top: -5,
              child: AnimatedScale(
                scale: visible ? 1 : 0,
                duration: const Duration(milliseconds: 220),
                curve: visible ? Curves.easeOutBack : Curves.easeIn,
                child: Container(
                  constraints: const BoxConstraints(minWidth: 16),
                  height: 16,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: const Color(0xFFE5484D),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: scheme.surface, width: 1.5),
                  ),
                  child: Text(
                    visible ? text : '',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 9.5,
                      height: 1,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// 只在圆角矩形外侧画投影。
class _OuterShadowPainter extends CustomPainter {
  const _OuterShadowPainter({required this.radius, required this.color});

  final double radius;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(radius),
    );
    final outside = Path.combine(
      PathOperation.difference,
      Path()..addRect((Offset.zero & size).inflate(60)),
      Path()..addRRect(rrect),
    );
    canvas
      ..save()
      ..clipPath(outside);
    final paint = Paint()
      ..color = color
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 14);
    canvas
      ..drawRRect(rrect.shift(const Offset(0, 8)), paint)
      ..restore();
  }

  @override
  bool shouldRepaint(_OuterShadowPainter old) =>
      old.radius != radius || old.color != color;
}
