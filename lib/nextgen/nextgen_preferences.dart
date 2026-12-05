// Device preferences for the NextGen interface.
//
// The app has one interface: NextGen. Only how it looks and which connection
// it opens on launch are kept here.
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A chat a notification tap asked NextGen to open.
typedef NgOpenRequest = ({
  String connectionId,
  String sessionId,
  String? sessionProfile,
});

/// Set by the app root when a notification is tapped while NextGen runs.
/// NextGen switches to the connection, opens the chat and clears it.
final ValueNotifier<NgOpenRequest?> nextGenOpenRequest = ValueNotifier(null);

/// Routes a notification tap to NextGen. Returns false when the payload names
/// no chat.
bool routeNotificationToNextGen(
  String? connectionId,
  String? sessionId, {
  String? sessionProfile,
}) {
  if (connectionId == null || connectionId.isEmpty) return false;
  if (sessionId == null || sessionId.isEmpty) return false;
  final profile = sessionProfile?.trim();
  // `default` is the gateway's own profile; NextGen treats it as no override.
  final scoped = profile == null || profile.isEmpty || profile == 'default'
      ? null
      : profile;
  nextGenOpenRequest.value = (
    connectionId: connectionId,
    sessionId: sessionId,
    sessionProfile: scoped,
  );
  return true;
}

/// An approval answered from a notification's button while NextGen runs.
typedef NgNotificationAnswer = ({
  String connectionId,
  String? sessionId,
  String requestId,
  String choice,
});

/// Set by the app root when an approval notification's button is pressed;
/// NextGen answers the request on its socket and clears it.
final ValueNotifier<NgNotificationAnswer?> nextGenNotificationAnswer =
    ValueNotifier(null);

/// Routes an approval button to NextGen.
bool routeNotificationAnswerToNextGen({
  required String? connectionId,
  required String? sessionId,
  required String? requestId,
  required String? choice,
}) {
  if (connectionId == null || connectionId.isEmpty) return false;
  if (requestId == null || requestId.isEmpty || choice == null) return false;
  nextGenNotificationAnswer.value = (
    connectionId: connectionId,
    sessionId: sessionId,
    requestId: requestId,
    choice: choice,
  );
  return true;
}

/// Whether a NextGen turn is running, so the app root keeps the process up
/// (its foreground service) while the app is in the background, as Kyllene's
/// ChatService does.
final ValueNotifier<bool> nextGenTurnActive = ValueNotifier(false);

/// The accents NextGen offers (Kyllene's palette: one blue, five others).
enum NgAccent { blue, violet, green, orange, pink, teal }

/// How NextGen paints its surfaces.
enum NgStyle {
  /// Solid graphite panels that step up in lightness (the original look).
  graphite,

  /// Translucent, lightly bordered panes over a near-black canvas.
  glass,
}

/// Look-and-feel settings for NextGen, observed by its theme.
class NextGenLook extends ChangeNotifier {
  NextGenLook._();
  static final NextGenLook instance = NextGenLook._();

  ThemeMode themeMode = ThemeMode.system;
  NgAccent accent = NgAccent.blue;
  NgStyle style = NgStyle.graphite;
  bool pureBlack = false;

  /// Soft coloured light behind the top of each screen.
  bool glow = true;

  void _apply(void Function() change) {
    change();
    notifyListeners();
  }
}

abstract final class NextGenPreferences {
  static const currentConnectionKey = 'nextgen_current_connection';
  static const themeModeKey = 'nextgen_theme_mode';
  static const accentKey = 'nextgen_accent';
  static const styleKey = 'nextgen_style';
  static const pureBlackKey = 'nextgen_pure_black';
  static const glowKey = 'nextgen_glow';
  static const starredModelsKey = 'nextgen_starred_models';
  static const recentModelsKey = 'nextgen_recent_models';
  static const sidebarRowsKey = 'nextgen_sidebar_rows';
  static const sidebarTabKey = 'nextgen_sidebar_tab';
  static const sidebarCollapsedKey = 'nextgen_sidebar_collapsed';
  static const lastSessionKeyPrefix = 'nextgen_last_session.';
  static const lastSessionProfileKeyPrefix = 'nextgen_last_session_profile.';
  static const lastSessionReadOnlyKeyPrefix = 'nextgen_last_session_read_only.';
  static const tabsKeyPrefix = 'nextgen_tabs.';
  static const activeTabKeyPrefix = 'nextgen_active_tab.';

  /// How many chat rows the sidebar shows before Load more.
  static const int defaultSidebarRows = 15;
  static const int minSidebarRows = 5;
  static const int maxSidebarRows = 50;

  /// Observed by the open sidebar so a Settings change applies at once.
  static final ValueNotifier<int> sidebarRowsNotifier = ValueNotifier(
    defaultSidebarRows,
  );

  static int sidebarRows(SharedPreferences prefs) {
    final value = prefs.getInt(sidebarRowsKey) ?? defaultSidebarRows;
    return value.clamp(minSidebarRows, maxSidebarRows);
  }

  static Future<void> setSidebarRows(SharedPreferences prefs, int value) {
    final rows = value.clamp(minSidebarRows, maxSidebarRows);
    sidebarRowsNotifier.value = rows;
    return prefs.setInt(sidebarRowsKey, rows);
  }

  /// The sidebar tab last selected, so the drawer reopens where it was left.
  static String? sidebarTabName(SharedPreferences prefs) =>
      prefs.getString(sidebarTabKey);

  static Future<void> setSidebarTabName(SharedPreferences prefs, String name) =>
      prefs.setString(sidebarTabKey, name);

  /// Whether the permanent desktop sidebar is collapsed to a rail.
  static bool sidebarCollapsed(SharedPreferences prefs) =>
      prefs.getBool(sidebarCollapsedKey) ?? false;

  static Future<void> setSidebarCollapsed(
    SharedPreferences prefs,
    bool value,
  ) => prefs.setBool(sidebarCollapsedKey, value);

  /// Reads every NextGen preference into memory. Synchronous: the shared
  /// [SharedPreferences] instance is already loaded at startup.
  static void load(SharedPreferences prefs) {
    sidebarRowsNotifier.value = sidebarRows(prefs);
    final look = NextGenLook.instance;
    look.themeMode = switch (prefs.getString(themeModeKey)) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    look.accent = NgAccent.values.firstWhere(
      (a) => a.name == prefs.getString(accentKey),
      orElse: () => NgAccent.blue,
    );
    look.style = NgStyle.values.firstWhere(
      (s) => s.name == prefs.getString(styleKey),
      orElse: () => NgStyle.graphite,
    );
    look.pureBlack = prefs.getBool(pureBlackKey) ?? false;
    look.glow = prefs.getBool(glowKey) ?? true;
  }

  static String? currentConnectionId(SharedPreferences prefs) =>
      prefs.getString(currentConnectionKey);

  static Future<void> setCurrentConnectionId(
    SharedPreferences prefs,
    String? id,
  ) => id == null
      ? prefs.remove(currentConnectionKey)
      : prefs.setString(currentConnectionKey, id);

  static Future<void> setThemeMode(
    SharedPreferences prefs,
    ThemeMode mode,
  ) async {
    NextGenLook.instance._apply(() => NextGenLook.instance.themeMode = mode);
    await prefs.setString(themeModeKey, mode.name);
  }

  static Future<void> setAccent(
    SharedPreferences prefs,
    NgAccent accent,
  ) async {
    NextGenLook.instance._apply(() => NextGenLook.instance.accent = accent);
    await prefs.setString(accentKey, accent.name);
  }

  static Future<void> setStyle(SharedPreferences prefs, NgStyle style) async {
    NextGenLook.instance._apply(() => NextGenLook.instance.style = style);
    await prefs.setString(styleKey, style.name);
  }

  static Future<void> setPureBlack(SharedPreferences prefs, bool value) async {
    NextGenLook.instance._apply(() => NextGenLook.instance.pureBlack = value);
    await prefs.setBool(pureBlackKey, value);
  }

  static Future<void> setGlow(SharedPreferences prefs, bool value) async {
    NextGenLook.instance._apply(() => NextGenLook.instance.glow = value);
    await prefs.setBool(glowKey, value);
  }

  static List<String> starredModels(SharedPreferences prefs) =>
      prefs.getStringList(starredModelsKey) ?? const [];

  static Future<void> setStarredModels(
    SharedPreferences prefs,
    List<String> keys,
  ) => prefs.setStringList(starredModelsKey, keys);

  static List<String> recentModels(SharedPreferences prefs) =>
      prefs.getStringList(recentModelsKey) ?? const [];

  static Future<void> pushRecentModel(SharedPreferences prefs, String key) {
    final next = [key, ...recentModels(prefs).where((k) => k != key)];
    return prefs.setStringList(recentModelsKey, next.take(6).toList());
  }

  /// The chat NextGen last had open on [connectionId], reopened on launch.
  static String? lastSession(SharedPreferences prefs, String connectionId) =>
      prefs.getString('$lastSessionKeyPrefix$connectionId');

  /// The profile that chat lives on, so a bot or other-profile chat reopens
  /// there instead of on the connection's default profile.
  static String? lastSessionProfile(
    SharedPreferences prefs,
    String connectionId,
  ) => prefs.getString('$lastSessionProfileKeyPrefix$connectionId');

  /// Whether the restored last chat is a machine-owned run with no composer.
  static bool lastSessionReadOnly(
    SharedPreferences prefs,
    String connectionId,
  ) => prefs.getBool('$lastSessionReadOnlyKeyPrefix$connectionId') ?? false;

  static Future<void> setLastSession(
    SharedPreferences prefs,
    String connectionId,
    String? sessionId, {
    String? profile,
    bool readOnly = false,
  }) async {
    if (sessionId == null) {
      await prefs.remove('$lastSessionKeyPrefix$connectionId');
      await prefs.remove('$lastSessionProfileKeyPrefix$connectionId');
      await prefs.remove('$lastSessionReadOnlyKeyPrefix$connectionId');
      return;
    }
    await prefs.setString('$lastSessionKeyPrefix$connectionId', sessionId);
    if (readOnly) {
      await prefs.setBool('$lastSessionReadOnlyKeyPrefix$connectionId', true);
    } else {
      await prefs.remove('$lastSessionReadOnlyKeyPrefix$connectionId');
    }
    final scoped = profile?.trim();
    if (scoped == null || scoped.isEmpty || scoped == 'default') {
      await prefs.remove('$lastSessionProfileKeyPrefix$connectionId');
    } else {
      await prefs.setString(
        '$lastSessionProfileKeyPrefix$connectionId',
        scoped,
      );
    }
  }

  /// The desktop tab strip for [connectionId], as JSON written by the shell.
  static String? tabsJson(SharedPreferences prefs, String connectionId) =>
      prefs.getString('$tabsKeyPrefix$connectionId');

  static Future<void> setTabsJson(
    SharedPreferences prefs,
    String connectionId,
    String json,
  ) => prefs.setString('$tabsKeyPrefix$connectionId', json);

  /// Which tab was in front when the app last closed.
  static String? activeTabKey(SharedPreferences prefs, String connectionId) =>
      prefs.getString('$activeTabKeyPrefix$connectionId');

  static Future<void> setActiveTabKey(
    SharedPreferences prefs,
    String connectionId,
    String? key,
  ) {
    if (key == null || key.isEmpty) {
      return prefs.remove('$activeTabKeyPrefix$connectionId');
    }
    return prefs.setString('$activeTabKeyPrefix$connectionId', key);
  }
}
