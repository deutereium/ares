// NextGen must not inherit Classic colours from the Hermes theme it extends.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/theme/hermes_theme.dart';
import 'package:hermes_android/core/widgets/markdown_code_block.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';

void main() {
  final look = NextGenLook.instance;

  for (final brightness in Brightness.values) {
    test('$brightness NextGen theme replaces every Classic colour source', () {
      final c = NgColors.build(
        brightness,
        look.accent,
        look.pureBlack,
        look.glow,
      );
      final theme = nextGenTheme(brightness, look);

      // The classic base sets a gold text-selection/FAB/segmented theme;
      // NextGen must override all of them, not just ColorScheme.primary.
      expect(theme.textSelectionTheme.cursorColor, c.accent);
      expect(theme.textSelectionTheme.selectionHandleColor, c.accent);
      expect(
        theme.textSelectionTheme.selectionColor,
        c.accent.withValues(alpha: 0.28),
      );
      expect(theme.floatingActionButtonTheme.backgroundColor, c.accent);
      expect(theme.floatingActionButtonTheme.foregroundColor, c.onAccent);
      expect(
        theme.segmentedButtonTheme.style!.backgroundColor!.resolve(
          <WidgetState>{WidgetState.selected},
        ),
        c.thumb,
      );
      expect(theme.colorScheme.primary, c.accent);
      expect(theme.colorScheme.error, c.danger);

      // Shared widgets still on the classic token extension see NextGen's ink.
      final tokens = theme.extension<HermesTokens>()!;
      expect(tokens.accent, c.accent);
      expect(tokens.surface, c.surface);
      expect(tokens.raised, c.surface2);
      expect(tokens.muted, c.text3);
      expect(tokens.accent, isNot(HermesTokens.hermesGold));
    });
  }

  test('glass style uses translucent surfaces and stronger strokes', () {
    final dark = NgColors.build(
      Brightness.dark,
      NgAccent.blue,
      false,
      true,
      style: NgStyle.glass,
    );
    expect(dark.glass, isTrue);
    expect(dark.background, const Color(0xFF121214));
    expect(dark.surface.a, lessThan(1));
    expect(dark.userBubble.a, lessThan(1));
    expect(dark.strokeStrong.a, greaterThan(dark.stroke.a));

    final amoled = NgColors.build(
      Brightness.dark,
      NgAccent.blue,
      true,
      true,
      style: NgStyle.glass,
    );
    expect(amoled.glass, isTrue);
    expect(amoled.background, Colors.black);

    final graphite = NgColors.build(
      Brightness.dark,
      NgAccent.blue,
      false,
      true,
    );
    expect(graphite.glass, isFalse);
    expect(graphite.surface, const Color(0xFF16161A));

    look.style = NgStyle.glass;
    addTearDown(() => look.style = NgStyle.graphite);
    final theme = nextGenTheme(Brightness.dark, look);
    expect(theme.extension<NgColors>()!.glass, isTrue);
  });

  testWidgets('bash fences render as a NextGen terminal transcript', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: nextGenTheme(Brightness.dark, look),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: const Scaffold(
          body: SingleChildScrollView(
            child: MarkdownCodeBlock(
              code: '# list files\npwd \$HOME\nls -la',
              language: 'bash',
              showCopyLabel: true,
            ),
          ),
        ),
      ),
    );

    expect(find.byKey(const Key('markdown-code-block')), findsOneWidget);
    expect(find.byKey(const Key('markdown-code-block-copy')), findsOneWidget);
    expect(find.byIcon(Icons.terminal), findsOneWidget);
    // A prompt for each command, none for the comment / output lines.
    expect(find.text(r'$'), findsNWidgets(2));
    expect(find.text('BASH'), findsOneWidget);
  });

  testWidgets('non-shell fences keep line numbers', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: nextGenTheme(Brightness.dark, look),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: const Scaffold(
          body: MarkdownCodeBlock(code: 'line one\nline two', language: 'text'),
        ),
      ),
    );
    expect(find.text('1'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.byIcon(Icons.code), findsOneWidget);
  });
}
