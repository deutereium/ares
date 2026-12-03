// NextGen design tokens: graphite surfaces that step up in lightness instead
// of casting shadows, one accent, generous radii and Geist-sized type.
// Colour values follow Kyllene's "modern" palette (MIT).
import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/material.dart';

import '../../core/theme/hermes_theme.dart';
import '../nextgen_preferences.dart';

/// A few shared widgets (system chrome, slash highlighting, project sheets)
/// still read the classic [HermesTokens] extension. Re-seed it from the active
/// NextGen palette so no gold Classic colour leaks into a NextGen screen.
HermesPalette _hermesPaletteFor(NgAccent accent) => switch (accent) {
  NgAccent.blue => HermesPalette.blue,
  NgAccent.violet => HermesPalette.purple,
  NgAccent.green => HermesPalette.green,
  NgAccent.orange => HermesPalette.orange,
  NgAccent.pink => HermesPalette.pink,
  NgAccent.teal => HermesPalette.teal,
};

class _AccentColors {
  final Color accent;
  final Color onAccent;
  final Color text;
  final Color soft;
  const _AccentColors(this.accent, this.onAccent, this.text, this.soft);
}

const _darkText = Color(0xFF0A0A0C);
const _heraldBlue = Color(0xFF2F6BF5);

_AccentColors _accentColors(NgAccent accent, Brightness brightness) {
  final dark = brightness == Brightness.dark;
  if (accent == NgAccent.blue) {
    return dark
        ? _AccentColors(
            _heraldBlue,
            Colors.white,
            const Color(0xFF7AA5FF),
            const Color(0xFF4A84FE).withValues(alpha: 0.14),
          )
        : _AccentColors(
            _heraldBlue,
            Colors.white,
            const Color(0xFF1F56D6),
            _heraldBlue.withValues(alpha: 0.10),
          );
  }
  final (light, darkColor) = switch (accent) {
    NgAccent.violet => (const Color(0xFF7C3AED), const Color(0xFFA78BFA)),
    NgAccent.green => (const Color(0xFF137538), const Color(0xFF3FB950)),
    NgAccent.orange => (const Color(0xFFB04700), const Color(0xFFF0883E)),
    NgAccent.pink => (const Color(0xFFB0327E), const Color(0xFFF778BA)),
    NgAccent.teal => (const Color(0xFF0C6A84), const Color(0xFF22D3EE)),
    NgAccent.blue => (_heraldBlue, _heraldBlue),
  };
  return dark
      ? _AccentColors(
          darkColor,
          _darkText,
          darkColor,
          darkColor.withValues(alpha: 0.14),
        )
      : _AccentColors(
          light,
          Colors.white,
          light,
          light.withValues(alpha: 0.10),
        );
}

/// The swatch shown for an accent in Settings.
Color ngAccentSwatch(NgAccent accent, Brightness brightness) =>
    _accentColors(accent, brightness).accent;

/// NextGen colour roles. Widgets read these, never raw literals.
@immutable
class NgColors extends ThemeExtension<NgColors> {
  final Color background;
  final Color surface;
  final Color surface2;
  final Color surface3;
  final Color well;
  final Color thumb;
  final Color sheet;
  final Color input;
  final Color sidebar;
  final Color userBubble;
  final Color onUserBubble;
  final Color text;
  final Color text2;
  final Color text3;
  final Color textMuted;
  final Color accent;
  final Color onAccent;
  final Color accentText;
  final Color accentSoft;
  final Color inverse;
  final Color onInverse;
  final Color stroke;
  final Color strokeStrong;
  final Color danger;
  final Color success;
  final Color warning;
  final Color memory;

  /// Legendary gold→purple treatment for a landed self-improvement review:
  /// the travelling label gradient, its glyph, the detail, and the glow.
  final Color reviewGold;
  final Color reviewMid;
  final Color reviewPurple;
  final Color reviewIcon;
  final Color reviewMeta;
  final Color reviewGlow;

  final Color dangerSoft;
  final Color successSoft;
  final Color warningSoft;

  /// A dimming layer over media, and the content drawn on top of it.
  final Color scrim;
  final Color onScrim;
  final bool glow;

  /// Whether surfaces use the translucent glass treatment instead of solid
  /// graphite panels.
  final bool glass;

  /// The two stops of a glass pane's highlight gradient, top to bottom.
  final Color glassTop;
  final Color glassBottom;

  const NgColors({
    required this.background,
    required this.surface,
    required this.surface2,
    required this.surface3,
    required this.well,
    required this.thumb,
    required this.sheet,
    required this.input,
    required this.sidebar,
    required this.userBubble,
    required this.onUserBubble,
    required this.text,
    required this.text2,
    required this.text3,
    required this.textMuted,
    required this.accent,
    required this.onAccent,
    required this.accentText,
    required this.accentSoft,
    required this.inverse,
    required this.onInverse,
    required this.stroke,
    required this.strokeStrong,
    required this.danger,
    required this.success,
    required this.warning,
    required this.memory,
    required this.reviewGold,
    required this.reviewMid,
    required this.reviewPurple,
    required this.reviewIcon,
    required this.reviewMeta,
    required this.reviewGlow,
    required this.dangerSoft,
    required this.successSoft,
    required this.warningSoft,
    required this.scrim,
    required this.onScrim,
    required this.glow,
    this.glass = false,
    required this.glassTop,
    required this.glassBottom,
  });

  static NgColors? maybeOf(BuildContext context) =>
      Theme.of(context).extension<NgColors>();

  static NgColors of(BuildContext context) =>
      maybeOf(context) ??
      NgColors.build(Brightness.dark, NgAccent.blue, false, true);

  factory NgColors.build(
    Brightness brightness,
    NgAccent accent,
    bool pureBlack,
    bool glow, {
    NgStyle style = NgStyle.graphite,
  }) {
    final a = _accentColors(accent, brightness);
    final glass = style == NgStyle.glass;
    if (brightness == Brightness.light) {
      const danger = Color(0xFFCF222E);
      const success = Color(0xFF1A7F37);
      const warning = Color(0xFFB76E00);
      final line = const Color(0xFF0A0A1E);
      if (glass) {
        return NgColors(
          background: const Color(0xFFEFF1F6),
          surface: Colors.white.withValues(alpha: 0.26),
          surface2: Colors.white.withValues(alpha: 0.36),
          surface3: Colors.white.withValues(alpha: 0.50),
          well: Colors.white.withValues(alpha: 0.22),
          thumb: Colors.white,
          sheet: const Color(0xC8FFFFFF),
          input: Colors.white.withValues(alpha: 0.26),
          sidebar: const Color(0xC8FFFFFF),
          userBubble: a.accent,
          onUserBubble: a.onAccent,
          text: const Color(0xFF0A0A0C),
          text2: const Color(0xFF27272A),
          text3: const Color(0xFF6B6B75),
          textMuted: const Color(0xFF8E8E98),
          accent: a.accent,
          onAccent: a.onAccent,
          accentText: a.text,
          accentSoft: a.soft,
          inverse: const Color(0xFF0A0A0C),
          onInverse: Colors.white,
          stroke: line.withValues(alpha: 0.09),
          strokeStrong: line.withValues(alpha: 0.16),
          danger: danger,
          success: success,
          warning: warning,
          memory: const Color(0xFF7C3AED),
          reviewGold: const Color(0xFFB45309),
          reviewMid: const Color(0xFF8B5CF6),
          reviewPurple: const Color(0xFF6D28D9),
          reviewIcon: const Color(0xFF7C3AED),
          reviewMeta: const Color(0xFF6D28D9),
          reviewGlow: const Color(0x4D7C3AED),
          dangerSoft: danger.withValues(alpha: 0.09),
          successSoft: success.withValues(alpha: 0.10),
          warningSoft: warning.withValues(alpha: 0.10),
          scrim: const Color(0x59000000),
          onScrim: Colors.white,
          glow: glow,
          glass: true,
          glassTop: Colors.white.withValues(alpha: 0.55),
          glassBottom: Colors.white.withValues(alpha: 0.18),
        );
      }
      return NgColors(
        background: const Color(0xFFF7F7F9),
        surface: Colors.white,
        surface2: const Color(0xFFF1F1F5),
        surface3: const Color(0xFFE9E9EF),
        well: const Color(0xFFF3F3F7),
        thumb: Colors.white,
        sheet: Colors.white,
        input: Colors.white,
        sidebar: Colors.white,
        userBubble: a.accent,
        onUserBubble: a.onAccent,
        text: const Color(0xFF0A0A0C),
        text2: const Color(0xFF27272A),
        text3: const Color(0xFF6B6B75),
        textMuted: const Color(0xFF8E8E98),
        accent: a.accent,
        onAccent: a.onAccent,
        accentText: a.text,
        accentSoft: a.soft,
        inverse: const Color(0xFF0A0A0C),
        onInverse: Colors.white,
        stroke: line.withValues(alpha: 0.08),
        strokeStrong: line.withValues(alpha: 0.14),
        danger: danger,
        success: success,
        warning: warning,
        memory: const Color(0xFF7C3AED),
        reviewGold: const Color(0xFFB45309),
        reviewMid: const Color(0xFF8B5CF6),
        reviewPurple: const Color(0xFF6D28D9),
        reviewIcon: const Color(0xFF7C3AED),
        reviewMeta: const Color(0xFF6D28D9),
        reviewGlow: const Color(0x4D7C3AED),
        dangerSoft: danger.withValues(alpha: 0.09),
        successSoft: success.withValues(alpha: 0.10),
        warningSoft: warning.withValues(alpha: 0.10),
        scrim: const Color(0x59000000),
        onScrim: Colors.white,
        glow: glow,
        glassTop: Colors.white,
        glassBottom: Colors.white,
      );
    }
    const danger = Color(0xFFF85149);
    const success = Color(0xFF3FB950);
    const warning = Color(0xFFF5A524);
    if (glass) {
      return NgColors(
        // A lifted charcoal keeps the frosted panes readable; AMOLED still
        // gets true black when the user opts in.
        background: pureBlack ? Colors.black : const Color(0xFF121214),
        surface: Colors.white.withValues(alpha: 0.014),
        surface2: Colors.white.withValues(alpha: 0.026),
        surface3: Colors.white.withValues(alpha: 0.040),
        well: Colors.white.withValues(alpha: 0.008),
        thumb: Colors.white.withValues(alpha: 0.08),
        sheet: const Color(0xA8141418),
        input: Colors.white.withValues(alpha: 0.006),
        sidebar: const Color(0xA80B0B0E),
        userBubble: Colors.white.withValues(alpha: 0.032),
        onUserBubble: const Color(0xFFF4F4F6),
        text: const Color(0xFFF4F4F6),
        text2: const Color(0xFFD4D4D8),
        text3: const Color(0xFF8A8A94),
        textMuted: const Color(0xFF6B6B75),
        accent: a.accent,
        onAccent: a.onAccent,
        accentText: a.text,
        accentSoft: a.soft,
        inverse: const Color(0xFFF4F4F6),
        onInverse: const Color(0xFF0A0A0C),
        stroke: Colors.white.withValues(alpha: 0.09),
        strokeStrong: Colors.white.withValues(alpha: 0.16),
        danger: danger,
        success: success,
        warning: warning,
        memory: const Color(0xFFB69CFF),
        reviewGold: const Color(0xFFE7C060),
        reviewMid: const Color(0xFFB78BE8),
        reviewPurple: const Color(0xFFC4B5FD),
        reviewIcon: const Color(0xFFD8B4FE),
        reviewMeta: const Color(0xFFB9A7E6),
        reviewGlow: const Color(0x6BA78BFA),
        dangerSoft: danger.withValues(alpha: 0.14),
        successSoft: success.withValues(alpha: 0.13),
        warningSoft: warning.withValues(alpha: 0.13),
        scrim: const Color(0x73000000),
        onScrim: Colors.white,
        glow: glow,
        glass: true,
        glassTop: Colors.white.withValues(alpha: 0.035),
        glassBottom: Colors.white.withValues(alpha: 0.008),
      );
    }
    final bg = pureBlack ? Colors.black : const Color(0xFF0A0A0C);
    final surface = pureBlack
        ? const Color(0xFF111114)
        : const Color(0xFF16161A);
    return NgColors(
      background: bg,
      surface: surface,
      surface2: pureBlack ? const Color(0xFF17171C) : const Color(0xFF1C1C22),
      surface3: pureBlack ? const Color(0xFF1E1E24) : const Color(0xFF232329),
      well: pureBlack ? const Color(0xFF0C0C0E) : const Color(0xFF121215),
      thumb: const Color(0xFF2C2C33),
      sheet: pureBlack ? const Color(0xFF141418) : const Color(0xFF18181D),
      input: surface,
      sidebar: surface,
      userBubble: a.accent,
      onUserBubble: a.onAccent,
      text: const Color(0xFFF4F4F6),
      text2: const Color(0xFFD4D4D8),
      text3: const Color(0xFF8A8A94),
      textMuted: const Color(0xFF6B6B75),
      accent: a.accent,
      onAccent: a.onAccent,
      accentText: a.text,
      accentSoft: a.soft,
      inverse: const Color(0xFFF4F4F6),
      onInverse: const Color(0xFF0A0A0C),
      stroke: Colors.white.withValues(alpha: 0.07),
      strokeStrong: Colors.white.withValues(alpha: 0.12),
      danger: danger,
      success: success,
      warning: warning,
      memory: const Color(0xFFB69CFF),
      reviewGold: const Color(0xFFE7C060),
      reviewMid: const Color(0xFFB78BE8),
      reviewPurple: const Color(0xFFC4B5FD),
      reviewIcon: const Color(0xFFD8B4FE),
      reviewMeta: const Color(0xFFB9A7E6),
      reviewGlow: const Color(0x6BA78BFA),
      dangerSoft: danger.withValues(alpha: 0.14),
      successSoft: success.withValues(alpha: 0.13),
      warningSoft: warning.withValues(alpha: 0.13),
      scrim: const Color(0x73000000),
      onScrim: Colors.white,
      glow: glow,
      glassTop: surface,
      glassBottom: surface,
    );
  }

  @override
  NgColors copyWith() => this;

  @override
  NgColors lerp(ThemeExtension<NgColors>? other, double t) {
    if (other is! NgColors) return this;
    Color l(Color a, Color b) => Color.lerp(a, b, t)!;
    return NgColors(
      background: l(background, other.background),
      surface: l(surface, other.surface),
      surface2: l(surface2, other.surface2),
      surface3: l(surface3, other.surface3),
      well: l(well, other.well),
      thumb: l(thumb, other.thumb),
      sheet: l(sheet, other.sheet),
      input: l(input, other.input),
      sidebar: l(sidebar, other.sidebar),
      userBubble: l(userBubble, other.userBubble),
      onUserBubble: l(onUserBubble, other.onUserBubble),
      text: l(text, other.text),
      text2: l(text2, other.text2),
      text3: l(text3, other.text3),
      textMuted: l(textMuted, other.textMuted),
      accent: l(accent, other.accent),
      onAccent: l(onAccent, other.onAccent),
      accentText: l(accentText, other.accentText),
      accentSoft: l(accentSoft, other.accentSoft),
      inverse: l(inverse, other.inverse),
      onInverse: l(onInverse, other.onInverse),
      stroke: l(stroke, other.stroke),
      strokeStrong: l(strokeStrong, other.strokeStrong),
      danger: l(danger, other.danger),
      success: l(success, other.success),
      warning: l(warning, other.warning),
      memory: l(memory, other.memory),
      reviewGold: l(reviewGold, other.reviewGold),
      reviewMid: l(reviewMid, other.reviewMid),
      reviewPurple: l(reviewPurple, other.reviewPurple),
      reviewIcon: l(reviewIcon, other.reviewIcon),
      reviewMeta: l(reviewMeta, other.reviewMeta),
      reviewGlow: l(reviewGlow, other.reviewGlow),
      dangerSoft: l(dangerSoft, other.dangerSoft),
      successSoft: l(successSoft, other.successSoft),
      warningSoft: l(warningSoft, other.warningSoft),
      scrim: l(scrim, other.scrim),
      onScrim: l(onScrim, other.onScrim),
      glow: t < 0.5 ? glow : other.glow,
      glass: t < 0.5 ? glass : other.glass,
      glassTop: l(glassTop, other.glassTop),
      glassBottom: l(glassBottom, other.glassBottom),
    );
  }
}

/// NextGen radii.
abstract final class NgRadii {
  static const xs = 6.0;
  static const sm = 10.0;
  static const md = 14.0;
  static const lg = 20.0;
  static const xl = 26.0;
  static const full = 999.0;
}

/// NextGen glass effects.
abstract final class NgGlass {
  /// Backdrop blur radius for translucent glass panes.
  static const blur = 26.0;
}

/// NextGen type scale (Geist; hierarchy from size and colour steps).
abstract final class NgType {
  static const family = 'Geist';
  static const mono = 'GeistMono';

  static const display = TextStyle(
    fontFamily: family,
    fontSize: 32,
    height: 35 / 32,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.96,
  );
  static const title = TextStyle(
    fontFamily: family,
    fontSize: 22,
    height: 26 / 22,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.44,
  );
  static const heading = TextStyle(
    fontFamily: family,
    fontSize: 16,
    height: 21 / 16,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.16,
  );
  static const body = TextStyle(
    fontFamily: family,
    fontSize: 15,
    height: 1.5,
    letterSpacing: -0.075,
  );
  static const bodySmall = TextStyle(
    fontFamily: family,
    fontSize: 13.5,
    height: 19.5 / 13.5,
    letterSpacing: -0.07,
  );
  static const label = TextStyle(
    fontFamily: family,
    fontSize: 13,
    height: 17 / 13,
    fontWeight: FontWeight.w500,
  );
  static const caption = TextStyle(
    fontFamily: family,
    fontSize: 12,
    height: 16 / 12,
  );
  static const code = TextStyle(
    fontFamily: mono,
    fontSize: 12.5,
    height: 19.5 / 12.5,
  );
  static const eyebrow = TextStyle(
    fontFamily: family,
    fontSize: 11,
    height: 14 / 11,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.88,
  );
}

/// Builds the NextGen [ThemeData] for [brightness]. It deliberately overrides
/// every component theme the Classic base sets: inheriting any of them would
/// leak Classic's gold accent and typography into a NextGen screen (text
/// selection, FABs, segmented buttons, navigation chrome, and so on).
ThemeData nextGenTheme(Brightness brightness, NextGenLook look) {
  final c = NgColors.build(
    brightness,
    look.accent,
    look.pureBlack,
    look.glow,
    style: look.style,
  );
  final base = hermesTheme(brightness);
  final scheme = base.colorScheme.copyWith(
    brightness: brightness,
    primary: c.accent,
    onPrimary: c.onAccent,
    primaryContainer: c.accentSoft,
    onPrimaryContainer: c.accentText,
    secondary: c.accentText,
    onSecondary: c.onAccent,
    secondaryContainer: c.surface3,
    onSecondaryContainer: c.text,
    tertiary: c.accentText,
    surface: c.background,
    onSurface: c.text,
    onSurfaceVariant: c.text3,
    surfaceTint: c.accent,
    inversePrimary: c.accentText,
    surfaceContainerLowest: c.background,
    surfaceContainerLow: c.surface,
    surfaceContainer: c.surface,
    surfaceContainerHigh: c.surface2,
    surfaceContainerHighest: c.surface3,
    outline: c.strokeStrong,
    outlineVariant: c.stroke,
    error: c.danger,
    onError: Colors.white,
    errorContainer: c.dangerSoft,
    onErrorContainer: c.danger,
    inverseSurface: c.inverse,
    onInverseSurface: c.onInverse,
    primaryFixed: c.accentSoft,
    primaryFixedDim: c.accent,
    onPrimaryFixed: c.accentText,
    onPrimaryFixedVariant: c.accentText,
    secondaryFixed: c.surface3,
    secondaryFixedDim: c.surface3,
    onSecondaryFixed: c.text,
    onSecondaryFixedVariant: c.text2,
    tertiaryFixed: c.accentSoft,
    tertiaryFixedDim: c.accent,
    onTertiaryFixed: c.accentText,
    onTertiaryFixedVariant: c.accentText,
  );
  // Complete (inherit: false) styles, so Material's animated text styles can
  // lerp between theme values without an inherit mismatch.
  final fullBase = base.textTheme.bodyMedium!;
  TextStyle t(TextStyle s, [Color? color]) =>
      fullBase.merge(s).copyWith(color: color ?? c.text);
  final textTheme = base.textTheme
      .apply(fontFamily: NgType.family, bodyColor: c.text, displayColor: c.text)
      .copyWith(
        displaySmall: t(NgType.display),
        headlineSmall: t(NgType.title),
        titleLarge: t(NgType.title),
        titleMedium: t(NgType.heading),
        titleSmall: t(NgType.label),
        bodyLarge: t(NgType.body),
        bodyMedium: t(NgType.bodySmall),
        bodySmall: t(NgType.caption, c.text3),
        labelLarge: t(NgType.label),
        labelMedium: t(NgType.caption),
        labelSmall: t(NgType.eyebrow, c.text3),
      );
  // Classic widgets that were not ported still read HermesTokens. Re-tint the
  // extension instead of leaving the gold-seeded one from `hermesTheme`.
  final classicTokens =
      HermesTokens.forBrightness(
        brightness,
        palette: _hermesPaletteFor(look.accent),
      ).copyWith(
        surface: c.surface,
        raised: c.surface2,
        border: c.strokeStrong,
        onSurface: c.text,
        muted: c.text3,
        accent: c.accent,
        onAccent: c.onAccent,
        accentContainer: c.accentSoft,
        onAccentContainer: c.accentText,
        success: c.success,
        warning: c.warning,
        danger: c.danger,
        running: c.accent,
        blocked: c.warning,
      );
  final pill = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(NgRadii.full),
  );
  final inputTheme = InputDecorationTheme(
    filled: true,
    fillColor: c.input,
    hintStyle: t(NgType.body, c.textMuted),
    labelStyle: t(NgType.bodySmall, c.text3),
    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(NgRadii.md),
      borderSide: BorderSide(color: c.stroke),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(NgRadii.md),
      borderSide: BorderSide(color: c.stroke),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(NgRadii.md),
      borderSide: BorderSide(color: c.accent, width: 1.4),
    ),
  );
  final menuStyle = MenuStyle(
    backgroundColor: WidgetStatePropertyAll(c.sheet),
    surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
    shape: WidgetStatePropertyAll(
      RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(NgRadii.md),
        side: BorderSide(color: c.stroke),
      ),
    ),
  );
  final List<ThemeExtension<dynamic>> extensions = [
    for (final extension in base.extensions.values)
      if (extension is! NgColors && extension is! HermesTokens) extension,
    c,
    classicTokens,
  ];
  return base.copyWith(
    colorScheme: scheme,
    scaffoldBackgroundColor: c.background,
    canvasColor: c.background,
    disabledColor: c.textMuted,
    cardColor: c.surface,
    dividerColor: c.stroke,
    textTheme: textTheme,
    primaryTextTheme: textTheme,
    extensions: extensions,
    splashFactory: InkSparkle.splashFactory,
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.fuchsia: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.linux: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
        TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
      },
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: c.background,
      surfaceTintColor: Colors.transparent,
      foregroundColor: c.text,
      elevation: 0,
      scrolledUnderElevation: 0,
      systemOverlayStyle: hermesSystemUiStyle(
        classicTokens,
        navigationSurface: c.surface,
      ),
      titleTextStyle: t(NgType.heading),
    ),
    cardTheme: CardThemeData(
      color: c.surface,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(c.glass ? NgRadii.xl : NgRadii.lg),
        side: BorderSide(color: c.glass ? c.strokeStrong : c.stroke),
      ),
    ),
    dividerTheme: DividerThemeData(color: c.stroke, space: 1, thickness: 1),
    listTileTheme: ListTileThemeData(
      iconColor: c.text3,
      textColor: c.text,
      titleTextStyle: t(NgType.body),
      subtitleTextStyle: t(NgType.caption, c.text3),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(NgRadii.md),
      ),
    ),
    inputDecorationTheme: inputTheme,
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: c.accent,
        foregroundColor: c.onAccent,
        shape: pill,
        minimumSize: const Size(0, 48),
        textStyle: t(NgType.label.copyWith(fontSize: 15)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: c.text,
        side: BorderSide(color: c.strokeStrong),
        shape: pill,
        minimumSize: const Size(0, 44),
        textStyle: t(NgType.label),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: c.accentText,
        shape: pill,
        textStyle: t(NgType.label),
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: c.accent,
        foregroundColor: c.onAccent,
        disabledBackgroundColor: c.surface3,
        disabledForegroundColor: c.textMuted,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        shape: pill,
        minimumSize: const Size(0, 48),
        textStyle: t(NgType.label.copyWith(fontSize: 15)),
      ),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: c.accent,
      foregroundColor: c.onAccent,
      elevation: 0,
      focusElevation: 0,
      hoverElevation: 0,
      highlightElevation: 0,
      shape: const StadiumBorder(),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) return c.surface2;
          return states.contains(WidgetState.selected) ? c.thumb : c.well;
        }),
        foregroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) return c.textMuted;
          return states.contains(WidgetState.selected) ? c.text : c.text3;
        }),
        side: WidgetStatePropertyAll(BorderSide(color: c.stroke)),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(NgRadii.sm),
          ),
        ),
        textStyle: WidgetStatePropertyAll(t(NgType.label)),
      ),
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) return c.surface3;
        if (states.contains(WidgetState.error)) return c.danger;
        return states.contains(WidgetState.selected)
            ? c.accent
            : Colors.transparent;
      }),
      checkColor: WidgetStatePropertyAll(c.onAccent),
      side: WidgetStateBorderSide.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? BorderSide.none
            : BorderSide(
                color: states.contains(WidgetState.error)
                    ? c.danger
                    : c.strokeStrong,
                width: 1.5,
              ),
      ),
    ),
    radioTheme: RadioThemeData(
      fillColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) return c.textMuted;
        return states.contains(WidgetState.selected) ? c.accent : c.text3;
      }),
    ),
    sliderTheme: SliderThemeData(
      activeTrackColor: c.accent,
      inactiveTrackColor: c.surface3,
      thumbColor: c.accent,
      overlayColor: c.accentSoft,
      valueIndicatorColor: c.accent,
      valueIndicatorTextStyle: t(NgType.label, c.onAccent),
    ),
    dropdownMenuTheme: DropdownMenuThemeData(
      textStyle: t(NgType.bodySmall, c.text),
      inputDecorationTheme: inputTheme,
      menuStyle: menuStyle,
    ),
    searchBarTheme: SearchBarThemeData(
      backgroundColor: WidgetStatePropertyAll(c.input),
      surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
      textStyle: WidgetStatePropertyAll(t(NgType.body, c.text)),
      hintStyle: WidgetStatePropertyAll(t(NgType.body, c.textMuted)),
    ),
    searchViewTheme: SearchViewThemeData(
      backgroundColor: c.sheet,
      surfaceTintColor: Colors.transparent,
      headerTextStyle: t(NgType.bodySmall, c.text),
      headerHintStyle: t(NgType.bodySmall, c.textMuted),
      dividerColor: c.stroke,
    ),
    menuTheme: MenuThemeData(style: menuStyle),
    menuBarTheme: MenuBarThemeData(style: menuStyle),
    menuButtonTheme: MenuButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith((states) {
          return states.contains(WidgetState.selected)
              ? c.accentSoft
              : Colors.transparent;
        }),
        foregroundColor: WidgetStateProperty.resolveWith((states) {
          return states.contains(WidgetState.selected) ? c.accentText : c.text;
        }),
        iconColor: WidgetStateProperty.resolveWith((states) {
          return states.contains(WidgetState.selected) ? c.accentText : c.text3;
        }),
      ),
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: c.accent,
      selectionColor: c.accent.withValues(alpha: 0.28),
      selectionHandleColor: c.accent,
    ),
    tabBarTheme: TabBarThemeData(
      labelColor: c.accentText,
      unselectedLabelColor: c.text3,
      indicatorColor: c.accent,
      dividerColor: c.stroke,
      labelStyle: t(NgType.label),
      unselectedLabelStyle: t(NgType.label),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      indicatorColor: c.accentSoft,
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          color: states.contains(WidgetState.selected) ? c.accentText : c.text3,
        ),
      ),
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => t(
          NgType.caption,
          states.contains(WidgetState.selected) ? c.accentText : c.text3,
        ),
      ),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: c.surface,
      indicatorColor: c.accentSoft,
      selectedIconTheme: IconThemeData(color: c.accentText),
      unselectedIconTheme: IconThemeData(color: c.text3),
      selectedLabelTextStyle: t(NgType.caption, c.accentText),
      unselectedLabelTextStyle: t(NgType.caption, c.text3),
    ),
    navigationDrawerTheme: NavigationDrawerThemeData(
      backgroundColor: c.sidebar,
      surfaceTintColor: Colors.transparent,
      indicatorColor: c.accentSoft,
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          color: states.contains(WidgetState.selected) ? c.accentText : c.text3,
        ),
      ),
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => t(
          NgType.bodySmall,
          states.contains(WidgetState.selected) ? c.accentText : c.text3,
        ),
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? Colors.white : c.text3,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? c.accent : c.surface3,
      ),
      trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c.sheet,
      surfaceTintColor: Colors.transparent,
      modalBackgroundColor: c.sheet,
      showDragHandle: true,
      dragHandleColor: c.strokeStrong,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(NgRadii.xl)),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: c.sheet,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(NgRadii.lg),
      ),
      titleTextStyle: t(NgType.heading),
      contentTextStyle: t(NgType.bodySmall, c.text2),
    ),
    drawerTheme: DrawerThemeData(
      backgroundColor: c.sidebar,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: c.sheet,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(NgRadii.md),
        side: BorderSide(color: c.stroke),
      ),
      textStyle: t(NgType.bodySmall),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: c.inverse,
      contentTextStyle: t(NgType.bodySmall, c.onInverse),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(NgRadii.md),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: c.surface2,
      // Never pair the near-white dark-mode inverse surface with the default
      // light label. Selected chips use a tinted surface and explicit text.
      selectedColor: c.accentSoft,
      labelStyle: t(NgType.label, c.text),
      secondaryLabelStyle: t(NgType.label, c.text),
      checkmarkColor: c.text,
      side: BorderSide(color: c.stroke),
      shape: pill,
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: c.accent,
      linearTrackColor: c.surface3,
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: c.inverse,
        borderRadius: BorderRadius.circular(NgRadii.sm),
      ),
      textStyle: t(NgType.caption, c.onInverse),
    ),
  );
}
