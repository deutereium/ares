// Small building blocks shared by the NextGen screens: cards, pills, section
// labels, the top glow and a segmented control, all drawn from [NgColors].
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../theme/nextgen_theme.dart';
import '../nextgen_l10n.dart';

/// A page scaffold with Kyllene's soft accent glow behind the top edge.
class NgPage extends StatelessWidget {
  const NgPage({
    super.key,
    required this.title,
    required this.body,
    this.actions = const [],
    this.leading,
    this.floating,
    this.header,
  });

  final String title;
  final Widget body;
  final List<Widget> actions;
  final Widget? leading;
  final Widget? floating;

  /// Optional control strip between the app bar and the body, used by pages
  /// that scope their content to a profile (the selector lives here instead
  /// of as a trailing chip on the row that opened the page).
  final Widget? header;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    // The glow sits behind the whole page, app bar included, so it never
    // shows a hard edge where the body starts.
    return ColoredBox(
      color: c.background,
      child: NgGlow(
        child: Scaffold(
          backgroundColor: Colors.transparent,
          floatingActionButton: floating,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0,
            leading: leading,
            title: Text(title, style: NgType.heading.copyWith(color: c.text)),
            actions: actions,
          ),
          body: header == null
              ? body
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    header!,
                    Expanded(child: body),
                  ],
                ),
        ),
      ),
    );
  }
}

/// Paints the optional accent glow behind [child].
class NgGlow extends StatelessWidget {
  const NgGlow({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    if (!c.glow) return child;
    return Stack(
      children: [
        Positioned(
          top: -220,
          left: -120,
          right: -120,
          height: 440,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  colors: [
                    c.accent.withValues(alpha: 0.18),
                    c.accent.withValues(alpha: 0),
                  ],
                ),
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

/// Frosts the content behind [child] when the glass style is active.
class NgGlassPane extends StatelessWidget {
  const NgGlassPane({super.key, required this.child, this.borderRadius});

  final Widget child;
  final BorderRadius? borderRadius;

  @override
  Widget build(BuildContext context) {
    if (!NgColors.of(context).glass) return child;
    final radius = borderRadius ?? BorderRadius.circular(NgRadii.xl);
    return ClipRRect(
      borderRadius: radius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: NgGlass.blur, sigmaY: NgGlass.blur),
        child: child,
      ),
    );
  }
}

/// Paints [color] over a frosted backdrop when the glass style is active.
///
/// Unlike [NgGlassPane] this owns its background colour, so whole page
/// surfaces (drawers, panels) can be translucent and blurred in one step.
class NgGlassSurface extends StatelessWidget {
  const NgGlassSurface({
    super.key,
    required this.child,
    required this.color,
    this.borderRadius = BorderRadius.zero,
  });

  final Widget child;
  final Color color;
  final BorderRadius borderRadius;

  @override
  Widget build(BuildContext context) {
    final body = ColoredBox(color: color, child: child);
    if (!NgColors.of(context).glass) return body;
    return NgGlassPane(borderRadius: borderRadius, child: body);
  }
}

class NgCard extends StatelessWidget {
  const NgCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.onTap,
    this.color,
    this.borderColor,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final Color? color;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    if (c.glass) {
      final radius = BorderRadius.circular(NgRadii.xl);
      return NgGlassPane(
        borderRadius: radius,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: color,
            gradient: color == null
                ? LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [c.glassTop, c.glassBottom],
                  )
                : null,
            borderRadius: radius,
            border: Border.all(color: borderColor ?? c.strokeStrong),
          ),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: onTap,
              child: Padding(padding: padding, child: child),
            ),
          ),
        ),
      );
    }
    final radius = BorderRadius.circular(NgRadii.lg);
    return Material(
      color: color ?? c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(color: borderColor ?? c.stroke),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

/// Uppercase label above a group of rows.
class NgSectionLabel extends StatelessWidget {
  const NgSectionLabel(this.text, {super.key, this.trailing});
  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text.toUpperCase(),
              style: NgType.eyebrow.copyWith(color: c.text3),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// A row inside a card: icon, title, optional subtitle and trailing widget.
class NgRow extends StatelessWidget {
  const NgRow({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.trailing,
    this.onTap,
    this.danger = false,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final color = danger ? c.danger : c.text;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(NgRadii.md),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
        child: Row(
          children: [
            if (icon != null) ...[
              Icon(icon, size: 20, color: danger ? c.danger : c.text2),
              const SizedBox(width: 14),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: NgType.label.copyWith(color: color)),
                  if (subtitle != null && subtitle!.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle!,
                      style: NgType.caption.copyWith(color: c.text3),
                    ),
                  ],
                ],
              ),
            ),
            if (trailing != null) ...[const SizedBox(width: 12), trailing!],
            if (trailing == null && onTap != null)
              Icon(Icons.chevron_right, size: 18, color: c.text3),
          ],
        ),
      ),
    );
  }
}

/// A small rounded status pill.
class NgPill extends StatelessWidget {
  const NgPill(
    this.text, {
    super.key,
    this.tone = NgTone.neutral,
    this.icon,
    this.onTap,
  });

  final String text;
  final NgTone tone;
  final IconData? icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final (bg, fg) = switch (tone) {
      NgTone.neutral => (c.surface2, c.text2),
      NgTone.accent => (c.accentSoft, c.accentText),
      NgTone.success => (c.successSoft, c.success),
      NgTone.warning => (c.warningSoft, c.warning),
      NgTone.danger => (c.dangerSoft, c.danger),
    };
    final content = InkWell(
      customBorder: const StadiumBorder(),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 14, color: fg),
              const SizedBox(width: 5),
            ],
            Flexible(
              child: Text(
                text,
                overflow: TextOverflow.ellipsis,
                style: NgType.caption.copyWith(
                  color: fg,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    if (c.glass) {
      final radius = BorderRadius.circular(NgRadii.full);
      return NgGlassPane(
        borderRadius: radius,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: bg,
            borderRadius: radius,
            border: Border.all(color: c.strokeStrong),
          ),
          child: Material(color: Colors.transparent, child: content),
        ),
      );
    }
    return Material(color: bg, shape: const StadiumBorder(), child: content);
  }
}

enum NgTone { neutral, accent, success, warning, danger }

/// Primary full-width button.
class NgPrimaryButton extends StatelessWidget {
  const NgPrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.busy = false,
    this.icon,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool busy;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    return SizedBox(
      width: double.infinity,
      height: 50,
      child: FilledButton(
        style: FilledButton.styleFrom(
          backgroundColor: c.accent,
          foregroundColor: c.onAccent,
          disabledBackgroundColor: c.surface3,
          shape: const StadiumBorder(),
        ),
        onPressed: busy ? null : onPressed,
        child: busy
            ? SizedBox(
                width: 20,
                height: 20,
                child: NgSpinner(strokeWidth: 2, color: c.text2),
              )
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: 18),
                    const SizedBox(width: 8),
                  ],
                  Text(label),
                ],
              ),
      ),
    );
  }
}

/// Secondary full-width button.
class NgSecondaryButton extends StatelessWidget {
  const NgSecondaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    return SizedBox(
      width: double.infinity,
      height: 50,
      child: OutlinedButton(
        style: OutlinedButton.styleFrom(
          foregroundColor: c.text,
          side: BorderSide(color: c.strokeStrong),
          shape: const StadiumBorder(),
        ),
        onPressed: onPressed,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 18),
              const SizedBox(width: 8),
            ],
            Text(label),
          ],
        ),
      ),
    );
  }
}

/// Text field styled like Kyllene's inputs.
class NgField extends StatelessWidget {
  const NgField({
    super.key,
    required this.controller,
    this.label,
    this.hint,
    this.obscure = false,
    this.keyboardType,
    this.onSubmitted,
    this.suffix,
    this.autofocus = false,
    this.autofillHints,
    this.textInputAction,
    this.onChanged,
    this.errorText,
  });

  final TextEditingController controller;
  final String? label;
  final String? hint;
  final bool obscure;
  final TextInputType? keyboardType;
  final ValueChanged<String>? onSubmitted;
  final ValueChanged<String>? onChanged;
  final Widget? suffix;
  final bool autofocus;
  final Iterable<String>? autofillHints;
  final TextInputAction? textInputAction;
  final String? errorText;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(NgRadii.md),
      borderSide: BorderSide(color: c.stroke),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (label != null)
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 6),
            child: Text(label!, style: NgType.label.copyWith(color: c.text2)),
          ),
        _glass(
          c,
          TextField(
            controller: controller,
            obscureText: obscure,
            autocorrect: false,
            enableSuggestions: !obscure,
            keyboardType: keyboardType,
            autofocus: autofocus,
            autofillHints: autofillHints,
            textInputAction: textInputAction,
            onSubmitted: onSubmitted,
            onChanged: onChanged,
            style: NgType.body.copyWith(color: c.text),
            decoration: InputDecoration(
              hintText: hint,
              hintStyle: NgType.body.copyWith(color: c.textMuted),
              filled: true,
              fillColor: c.input,
              suffixIcon: suffix,
              errorText: errorText,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 14,
              ),
              border: border,
              enabledBorder: border,
              focusedBorder: border.copyWith(
                borderSide: BorderSide(color: c.accent, width: 1.5),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _glass(NgColors c, Widget field) {
    if (!c.glass) return field;
    return NgGlassPane(
      borderRadius: BorderRadius.circular(NgRadii.md),
      child: field,
    );
  }
}

/// Segmented choice control (Kyllene's theme and filter switchers).
class NgSegmented<T> extends StatelessWidget {
  const NgSegmented({
    super.key,
    required this.values,
    required this.selected,
    required this.labelOf,
    required this.onChanged,
  });

  final List<T> values;
  final T selected;
  final String Function(T) labelOf;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final control = Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: c.well,
        borderRadius: BorderRadius.circular(NgRadii.full),
      ),
      child: Row(
        children: [
          for (final v in values)
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onChanged(v),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  decoration: BoxDecoration(
                    color: v == selected ? c.thumb : Colors.transparent,
                    borderRadius: BorderRadius.circular(NgRadii.full),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    labelOf(v),
                    style: NgType.label.copyWith(
                      color: v == selected ? c.text : c.text3,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
    if (!c.glass) return control;
    return NgGlassPane(
      borderRadius: BorderRadius.circular(NgRadii.full),
      child: control,
    );
  }
}

/// A centred message for empty and error states.
class NgEmpty extends StatelessWidget {
  const NgEmpty({
    super.key,
    required this.icon,
    required this.title,
    this.body,
    this.action,
    this.titleWidget,
  });

  final Widget? titleWidget;
  final IconData icon;
  final String title;
  final String? body;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 36, color: c.text3),
            const SizedBox(height: 14),
            titleWidget ??
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: NgType.heading.copyWith(color: c.text),
                ),
            if (body != null) ...[
              const SizedBox(height: 6),
              Text(
                body!,
                textAlign: TextAlign.center,
                style: NgType.bodySmall.copyWith(color: c.text3),
              ),
            ],
            if (action != null) ...[const SizedBox(height: 18), action!],
          ],
        ),
      ),
    );
  }
}

/// A static "running" mark: a ring with a center dot.
///
/// Do not swap this for a [CircularProgressIndicator]. The sidebar sits on a
/// backdrop blur, so one indeterminate spinner keeps producing frames for as
/// long as a turn runs, and every frame re-rasterizes the whole window. That
/// pins a software-rendered desktop at a full core while nothing visible moves.
class NgRunningIndicator extends StatelessWidget {
  const NgRunningIndicator({super.key, this.size = 10, this.color});

  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final tone = color ?? NgColors.of(context).accent;
    return SizedBox(
      width: size,
      height: size,
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: tone.withValues(alpha: 0.5), width: 1.4),
        ),
        child: Center(
          child: SizedBox(
            width: size * 0.34,
            height: size * 0.34,
            child: DecoratedBox(
              decoration: BoxDecoration(shape: BoxShape.circle, color: tone),
            ),
          ),
        ),
      ),
    );
  }
}

/// An indeterminate ring that advances in discrete steps instead of asking
/// Flutter to produce a frame on every vsync tick.
///
/// A [CircularProgressIndicator] drives an [AnimationController] at the display
/// refresh rate. On a software-rendered desktop every one of those frames
/// re-rasterizes the window, which is why a single spinner can pin the llvmpipe
/// workers at 40% CPU. This painter only repaints eight times a second, so the
/// motion still reads as spinning while the raster cost drops by roughly an
/// order of magnitude. Set [value] for determinate progress; the timer then
/// stays off.
class NgSpinner extends StatefulWidget {
  const NgSpinner({
    super.key,
    this.size = 36,
    this.strokeWidth = 3.2,
    this.color,
    this.value,
  });

  final double size;
  final double strokeWidth;
  final Color? color;
  final double? value;

  @override
  State<NgSpinner> createState() => _NgSpinnerState();
}

class _NgSpinnerState extends State<NgSpinner> {
  static const _frames = 12;
  static const _interval = Duration(milliseconds: 125);
  static const _sweep = math.pi * 1.45;

  Timer? _timer;
  int _frame = 0;
  bool _animating = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncMotion();
  }

  @override
  void didUpdateWidget(NgSpinner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value == null && widget.value != null) _setAnimating(false);
    if (oldWidget.value != null && widget.value == null) _syncMotion();
  }

  void _syncMotion() {
    final animate =
        widget.value == null &&
        !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.valuesOf(context).enabled;
    _setAnimating(animate);
  }

  void _setAnimating(bool animate) {
    if (_animating == animate) return;
    _animating = animate;
    _timer?.cancel();
    _timer = null;
    if (!animate) {
      if (mounted) setState(() {});
      return;
    }
    _timer = Timer.periodic(_interval, (_) {
      if (!mounted) return;
      setState(() => _frame = (_frame + 1) % _frames);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? Theme.of(context).colorScheme.primary;
    return RepaintBoundary(
      child: SizedBox.square(
        dimension: widget.size,
        child: CustomPaint(
          painter: _NgSpinnerPainter(
            frame: _frame,
            frames: _frames,
            value: widget.value,
            color: color,
            strokeWidth: widget.strokeWidth,
          ),
        ),
      ),
    );
  }
}

class _NgSpinnerPainter extends CustomPainter {
  const _NgSpinnerPainter({
    required this.frame,
    required this.frames,
    required this.value,
    required this.color,
    required this.strokeWidth,
  });

  final int frame;
  final int frames;
  final double? value;
  final Color color;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = (size.shortestSide - strokeWidth) / 2;
    if (radius <= 0) return;
    final rect = Rect.fromCircle(
      center: size.center(Offset.zero),
      radius: radius,
    );
    final track = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..color = color.withValues(alpha: 0.18);
    canvas.drawArc(rect, 0, math.pi * 2, false, track);

    final progress = value;
    final sweep = progress == null
        ? _NgSpinnerState._sweep
        : math.pi * 2 * progress.clamp(0.0, 1.0);
    if (sweep <= 0) return;
    final start = progress == null
        ? -math.pi / 2 +
              (_NgSpinnerState._frames - frame) * (math.pi * 2 / frames)
        : -math.pi / 2;
    final arc = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..color = color;
    canvas.drawArc(rect, start, sweep, false, arc);
  }

  @override
  bool shouldRepaint(_NgSpinnerPainter oldDelegate) =>
      oldDelegate.frame != frame ||
      oldDelegate.value != value ||
      oldDelegate.color != color ||
      oldDelegate.strokeWidth != strokeWidth;
}

/// A pulsing placeholder block used while content loads.
class NgSkeleton extends StatefulWidget {
  const NgSkeleton({
    super.key,
    this.height = 14,
    this.width,
    this.radius = NgRadii.sm,
  });

  final double height;
  final double? width;
  final double radius;

  @override
  State<NgSkeleton> createState() => _NgSkeletonState();
}

class _NgSkeletonState extends State<NgSkeleton> {
  /// A skeleton is meant to cover a short load. When the data never arrives
  /// (a stuck request or a gateway that keeps re-listing), an endless pulse
  /// keeps Flutter producing frames forever, which on a software-rendered
  /// desktop pins the llvmpipe workers at a full core. Pulse in coarse steps
  /// for a bounded stretch, then rest on a static tint.
  static const _pulseBudget = Duration(seconds: 12);
  static const _step = Duration(milliseconds: 250);

  Timer? _pulse;
  Timer? _pulseCap;
  bool _lit = false;
  bool _finished = false;

  @override
  void initState() {
    super.initState();
    _startPulse();
  }

  void _startPulse() {
    if (_pulse != null || _finished) return;
    _pulse = Timer.periodic(_step, (_) {
      if (mounted) setState(() => _lit = !_lit);
    });
    _pulseCap = Timer(_pulseBudget, _finishPulse);
  }

  void _stopPulse() {
    _pulse?.cancel();
    _pulseCap?.cancel();
    _pulse = null;
    _pulseCap = null;
    if (_lit && mounted) setState(() => _lit = false);
  }

  void _finishPulse() {
    _stopPulse();
    _finished = true;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) ||
        !TickerMode.valuesOf(context).enabled) {
      _stopPulse();
    } else {
      _startPulse();
    }
  }

  @override
  void dispose() {
    _pulse?.cancel();
    _pulseCap?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    return Container(
      width: widget.width,
      height: widget.height,
      decoration: BoxDecoration(
        color: Color.lerp(c.surface2, c.surface3, _lit ? 0.8 : 0.2),
        borderRadius: BorderRadius.circular(widget.radius),
      ),
    );
  }
}

/// A stack of pulsing rows, sized like the list they stand in for.
class NgSkeletonList extends StatelessWidget {
  const NgSkeletonList({
    super.key,
    this.rows = 6,
    this.height = 56,
    this.padding = const EdgeInsets.fromLTRB(10, 6, 10, 6),
    this.gap = 6,
  });

  final int rows;
  final double height;
  final EdgeInsetsGeometry padding;
  final double gap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding,
      child: Column(
        children: [
          for (var i = 0; i < rows; i++)
            Padding(
              padding: EdgeInsets.only(bottom: i == rows - 1 ? 0 : gap),
              child: NgSkeleton(height: height, radius: NgRadii.md),
            ),
        ],
      ),
    );
  }
}

/// A rounded bottom sheet in NextGen colours.
Future<T?> showNgSheet<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  bool scrollControlled = true,
  double? desktopHeight,
  bool desktopDialog = true,
}) {
  final c = NgColors.of(context);
  const radius = BorderRadius.vertical(top: Radius.circular(NgRadii.xl));
  if (desktopDialog && MediaQuery.sizeOf(context).width >= 900) {
    final dialogRadius = BorderRadius.circular(NgRadii.xl);
    return showDialog<T>(
      context: context,
      barrierColor: Theme.of(context).colorScheme.scrim.withValues(alpha: 0.42),
      builder: (dialogContext) {
        final size = MediaQuery.sizeOf(dialogContext);
        final maxHeight = size.height * 0.84;
        final height = desktopHeight == null
            ? maxHeight
            : (desktopHeight < maxHeight ? desktopHeight : maxHeight);
        return Dialog(
          backgroundColor: Colors.transparent,
          elevation: 0,
          insetPadding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: 680, maxHeight: maxHeight),
            child: NgGlassPane(
              borderRadius: dialogRadius,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: c.sheet,
                  borderRadius: dialogRadius,
                  border: Border.all(color: c.strokeStrong),
                ),
                child: ClipRRect(
                  borderRadius: dialogRadius,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: height,
                      minHeight: desktopHeight == null ? 0 : height,
                    ),
                    child: Material(
                      type: MaterialType.transparency,
                      child: builder(dialogContext),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
  if (!c.glass) {
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: scrollControlled,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: c.sheet,
      shape: const RoundedRectangleBorder(borderRadius: radius),
      constraints: const BoxConstraints(maxWidth: 560),
      builder: builder,
    );
  }
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: scrollControlled,
    useSafeArea: true,
    showDragHandle: false,
    backgroundColor: Colors.transparent,
    barrierColor: Theme.of(context).colorScheme.scrim.withValues(alpha: 0.42),
    shape: const RoundedRectangleBorder(borderRadius: radius),
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (sheetContext) => NgGlassPane(
      borderRadius: radius,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.sheet,
          borderRadius: radius,
          border: Border(top: BorderSide(color: c.strokeStrong)),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: Stack(
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 18),
                child: builder(sheetContext),
              ),
              Positioned(
                top: 8,
                left: 0,
                right: 0,
                child: Center(
                  child: Container(
                    width: 32,
                    height: 4,
                    decoration: BoxDecoration(
                      color: c.strokeStrong,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// A dialog that frosts whatever is behind it in the glass style.
Future<T?> showNgDialog<T>(BuildContext context, WidgetBuilder builder) {
  final c = NgColors.of(context);
  if (!c.glass) return showDialog<T>(context: context, builder: builder);
  return showDialog<T>(
    context: context,
    barrierColor: Theme.of(context).colorScheme.scrim.withValues(alpha: 0.42),
    builder: (dialogContext) => NgGlassPane(
      borderRadius: BorderRadius.circular(NgRadii.lg),
      child: builder(dialogContext),
    ),
  );
}

/// Short snackbar.
void ngToast(BuildContext context, String message) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  messenger?.hideCurrentSnackBar();
  messenger?.showSnackBar(
    SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
  );
}

/// Asks for a line of text (rename etc.).
Future<String?> ngPromptText(
  BuildContext context, {
  required String title,
  String initial = '',
  String? confirm,
  int maxLines = 1,
}) async {
  final controller = TextEditingController(text: initial);
  final result = await showNgDialog<String>(
    context,
    (context) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: controller,
        autofocus: true,
        minLines: 1,
        maxLines: maxLines,
        onSubmitted: maxLines == 1 ? (v) => Navigator.pop(context, v) : null,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(ngL.ng_cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, controller.text),
          child: Text(confirm ?? ngL.ng_save),
        ),
      ],
    ),
  );
  controller.dispose();
  return result;
}

/// Asks to confirm a destructive action.
Future<bool> ngConfirm(
  BuildContext context, {
  required String title,
  required String body,
  String? confirm,
}) async {
  final c = NgColors.of(context);
  final ok = await showNgDialog<bool>(
    context,
    (context) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(ngL.ng_cancel),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: c.danger),
          onPressed: () => Navigator.pop(context, true),
          child: Text(confirm ?? ngL.ng_delete),
        ),
      ],
    ),
  );
  return ok ?? false;
}

/// "3m ago"-style relative time.
String ngAgo(DateTime? time) {
  if (time == null) return '';
  final d = DateTime.now().difference(time);
  if (d.inSeconds < 60) return 'now';
  if (d.inMinutes < 60) return '${d.inMinutes}m';
  if (d.inHours < 24) return '${d.inHours}h';
  if (d.inDays < 7) return '${d.inDays}d';
  if (d.inDays < 365) return '${(d.inDays / 7).floor()}w';
  return '${(d.inDays / 365).floor()}y';
}

String ngCompactNumber(num n) {
  if (n >= 1e9) return '${(n / 1e9).toStringAsFixed(1)}B';
  if (n >= 1e6) return '${(n / 1e6).toStringAsFixed(1)}M';
  if (n >= 1e3) return '${(n / 1e3).toStringAsFixed(1)}k';
  return n.toStringAsFixed(n is int ? 0 : 0);
}

/// A message or tool call's time: "3:45 PM" today, "12 Nov, 3:45 PM" this
/// year, else with the year. [seconds] adds seconds, for tool calls that
/// can run several to a minute. Follows the phone's 24-hour setting.
String ngStamp(BuildContext context, DateTime time, {bool seconds = false}) {
  final local = time.toLocal();
  final now = DateTime.now();
  final h24 = MediaQuery.maybeAlwaysUse24HourFormatOf(context) ?? false;
  var locale = Localizations.maybeLocaleOf(context)?.toString() ?? 'en';
  if (!DateFormat.localeExists(locale)) {
    locale = Localizations.maybeLocaleOf(context)?.languageCode ?? 'en';
    if (!DateFormat.localeExists(locale)) locale = 'en';
  }
  DateFormat clock() => seconds
      ? (h24 ? DateFormat.Hms(locale) : DateFormat.jms(locale))
      : (h24 ? DateFormat.Hm(locale) : DateFormat.jm(locale));
  try {
    final sameDay =
        local.year == now.year &&
        local.month == now.month &&
        local.day == now.day;
    if (sameDay) return clock().format(local);
    final date = local.year == now.year
        ? DateFormat.MMMd(locale)
        : DateFormat.yMMMd(locale);
    return '${date.format(local)}, ${clock().format(local)}';
  } catch (_) {
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }
}
