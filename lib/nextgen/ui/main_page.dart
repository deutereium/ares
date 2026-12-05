// The NextGen main screen: the sidebar drawer beside one open chat.
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/models/hermes_project.dart';
import '../../core/models/session.dart';
import '../../core/services/notification_prefs.dart';
import '../../core/services/connection_mutation_barrier.dart';
import '../../core/services/turn_notification_service.dart';
import '../../core/utils/session_sources.dart';
import '../data/nextgen_gateway.dart';
import '../data/nextgen_bots.dart';
import '../data/chat_controller.dart';
import '../data/group_chat_controller.dart';
import '../nextgen_preferences.dart';
import 'artifacts_page.dart';
import 'capabilities_page.dart';
import 'chat_view.dart';
import 'group_chat_page.dart';
import 'group_create_sheet.dart';
import 'insights_page.dart';
import 'kanban_page.dart';
import 'more_page.dart';
import 'nextgen_scope.dart';
import 'pets_page.dart';
import 'profile_switcher.dart';
import 'scheduled_page.dart';
import 'sessions_sidebar.dart';
import 'settings_page.dart';
import 'slash_suggestions.dart';
import '../theme/nextgen_theme.dart';
import 'widgets.dart';
import '../nextgen_l10n.dart';

/// Whether a New Chat request is a no-op: a blank chat on the target store is
/// already open. A blank chat on another profile is a real switch, so going
/// back to the server default must still open a fresh chat there.
bool ngIsRedundantBlankNewChat({
  required String? targetProfile,
  required String? currentProfile,
  required bool isNew,
  required bool empty,
  required bool noWorkingDirectory,
  required String? ownProfile,
}) =>
    targetProfile == null &&
    isNew &&
    empty &&
    noWorkingDirectory &&
    (currentProfile == null || currentProfile == ownProfile);

class NgMainPage extends StatelessWidget {
  const NgMainPage({super.key});

  @override
  Widget build(BuildContext context) =>
      _NgMainContent(key: ObjectKey(NgScope.of(context).gateway));
}

class _NgMainContent extends StatefulWidget {
  const _NgMainContent({super.key});

  @override
  State<_NgMainContent> createState() => _NgMainPageState();
}

/// One desktop tab: a stored session, a bot chat or a not-yet-created chat.
class _NgTab {
  _NgTab({
    required this.key,
    this.id,
    this.profile,
    this.title = '',
    this.botName,
    this.botDescription,
    this.workingDirectory,
    this.readOnly = false,
  });

  String key;
  String? id;
  String? profile;
  String title;
  String? botName;
  String? botDescription;
  String? workingDirectory;
  bool readOnly;
  NgChatController? controller;

  String? get canonicalKey => id == null ? null : '${profile ?? ''}\u0000$id';

  Map<String, Object?> toJson() => {
    'key': key,
    'id': id,
    'profile': profile,
    'title': title,
    'botName': botName,
    'botDescription': botDescription,
    'workingDirectory': workingDirectory,
    'readOnly': readOnly,
  };

  static _NgTab? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final profile = raw['profile'];
    final title = raw['title'];
    final botName = raw['botName'];
    final botDescription = raw['botDescription'];
    final workingDirectory = raw['workingDirectory'];
    final readOnly = raw['readOnly'] == true;
    final savedKey = raw['key'];
    final tabId = id is String && id.isNotEmpty ? id : null;
    final tabProfile = profile is String && profile.isNotEmpty ? profile : null;
    final tabTitle = title is String ? title : '';
    final computedKey = tabId == null
        ? 'draft\u0000${DateTime.now().microsecondsSinceEpoch}'
        : '${tabProfile ?? ''}\u0000$tabId';
    final tabKey = savedKey is String && savedKey.isNotEmpty
        ? savedKey
        : computedKey;
    return _NgTab(
      key: tabKey,
      id: tabId,
      profile: tabProfile,
      title: tabTitle,
      botName: botName is String ? botName : null,
      botDescription: botDescription is String ? botDescription : null,
      workingDirectory:
          workingDirectory is String && workingDirectory.isNotEmpty
          ? workingDirectory
          : null,
      readOnly: readOnly,
    );
  }
}

class _NgMainPageState extends State<_NgMainContent>
    with WidgetsBindingObserver {
  final _scaffold = GlobalKey<ScaffoldState>();
  NgSessionsModel? _sessions;
  NgBotsModel? _bots;
  NgChatController? _chat;
  NgSidebarTab _sidebarTab = NgSidebarTab.sessions;
  bool _foreground = true;
  NextGenGateway? _notificationGateway;
  Object? _notificationMutation;

  /// LRU cache of recently-viewed chat controllers. Keeps parsed transcripts
  /// in memory so switching back doesn't re-fetch multi-MB history pages.
  /// Max 3 parked + 1 active = 4 total.
  final LinkedHashMap<String, NgChatController> _cache = LinkedHashMap();
  static const _maxCached = 3;
  int _draftSeq = 0;

  /// Desktop tab strip state, restored from and written to preferences.
  final List<_NgTab> _tabs = [];
  String? _activeTabKey;
  bool _tabsRestored = false;
  final _tabScroll = ScrollController();

  bool get _isDesktopPlatform =>
      defaultTargetPlatform == TargetPlatform.linux ||
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.windows;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    nextGenOpenRequest.addListener(_onOpenRequest);
    nextGenNotificationAnswer.addListener(_onNotificationAnswer);
    if (_isDesktopPlatform) {
      HardwareKeyboard.instance.addHandler(_handleGlobalKey);
    }
  }

  /// Ctrl/Cmd+T opens a new chat from anywhere in the window, not only while
  /// the composer owns focus.
  bool _handleGlobalKey(KeyEvent event) {
    if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.keyT) {
      return false;
    }
    final keyboard = HardwareKeyboard.instance;
    if (!keyboard.isControlPressed && !keyboard.isMetaPressed) return false;
    if (keyboard.isAltPressed || keyboard.isShiftPressed) return false;
    // A dialog or a pushed settings page owns the screen; don't spawn a chat
    // behind it. It may itself handle Ctrl/Cmd+T.
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    _newChat();
    return true;
  }

  @override
  void dispose() {
    if (_isDesktopPlatform) {
      HardwareKeyboard.instance.removeHandler(_handleGlobalKey);
    }
    _tabScroll.dispose();
    nextGenOpenRequest.removeListener(_onOpenRequest);
    nextGenNotificationAnswer.removeListener(_onNotificationAnswer);
    _requestSub?.cancel();
    _withdrawnSub?.cancel();
    _watchedGateway?.removeListener(_onGatewayChanged);
    _pendingAnswerTimeout?.cancel();
    _chat?.removeListener(_onChatChanged);
    nextGenTurnActive.value = false;
    WidgetsBinding.instance.removeObserver(this);
    _chat?.dispose();
    for (final c in _cache.values) {
      // A just-created Project chat may already be indexed by its stored id.
      if (!identical(c, _chat)) c.dispose();
    }
    _cache.clear();
    _sessions?.dispose();
    _bots?.dispose();
    super.dispose();
  }

  /// The chat a notification tap asked for, when it belongs to this
  /// connection. Consumed so it opens once.
  ({String sessionId, String? sessionProfile})? _takeOpenRequest(
    String connectionId,
  ) {
    final request = nextGenOpenRequest.value;
    if (request == null || request.connectionId != connectionId) return null;
    nextGenOpenRequest.value = null;
    return (
      sessionId: request.sessionId,
      sessionProfile: request.sessionProfile,
    );
  }

  void _onOpenRequest() {
    if (!mounted) return;
    final scope = NgScope.of(context);
    final request = _takeOpenRequest(scope.connection.id);
    if (request == null) return;
    _scaffold.currentState?.closeDrawer();
    if (request.sessionId == _chat?.storedId &&
        request.sessionProfile == _chat?.sessionProfile) {
      return;
    }
    _openId(
      request.sessionId,
      '',
      sessionProfile: request.sessionProfile,
      identity: _identityForProfile(request.sessionProfile, request.sessionId),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = NgScope.of(context);
    // The first refresh may win the race with the warm-up; refresh again once
    // the profile list is known so the sidebar cannot stay single-profile.
    unawaited(warmNgProfiles(scope).then((_) => _sessions?.refresh()));
    if (!identical(_notificationGateway, scope.gateway)) {
      _notificationGateway = scope.gateway;
      _notificationMutation = ConnectionMutationBarrier.capture(
        scope.connection.id,
      );
    }
    final sessions = _sessions;
    if (sessions == null) {
      final tab = NextGenPreferences.sidebarTabName(scope.prefs);
      if (tab != null) {
        _sidebarTab = NgSidebarTab.values.firstWhere(
          (value) => value.name == tab,
          orElse: () => NgSidebarTab.sessions,
        );
      }
      _sessions = NgSessionsModel(scope)..isKnownRunning = _knownRunning;
      _bots = NgBotsModel(scope)..isKnownRunning = _knownRunning;
      _bots!.startPolling();
      unawaited(_sessions!.refresh());
      _NgTab? restored;
      if (!_tabsRestored) {
        _tabsRestored = true;
        if (_isDesktopPlatform) restored = _restoreTabs(scope);
      }
      final request = _takeOpenRequest(scope.connection.id);
      if (request != null) {
        _openId(
          request.sessionId,
          '',
          initial: true,
          sessionProfile: request.sessionProfile,
          identity: _identityForProfile(
            request.sessionProfile,
            request.sessionId,
          ),
        );
      } else if (restored != null) {
        _activeTabKey = restored.key;
        _openId(
          restored.id,
          restored.title,
          initial: true,
          sessionProfile: restored.profile,
          identity: _identityForTab(restored),
          workingDirectory: restored.workingDirectory,
          readOnly: restored.readOnly,
          tabKey: restored.key,
        );
      } else {
        final last = NextGenPreferences.lastSession(
          scope.prefs,
          scope.connection.id,
        );
        final lastReadOnly = NextGenPreferences.lastSessionReadOnly(
          scope.prefs,
          scope.connection.id,
        );
        var profile = NextGenPreferences.lastSessionProfile(
          scope.prefs,
          scope.connection.id,
        );
        // A profile removed on the gateway must not restore a chat that would
        // immediately fail; fall back to the connection's own profile.
        if (profile != null) {
          final known = cachedNgProfiles(scope);
          if (known != null && !known.contains(profile)) profile = null;
        }
        _openId(
          last,
          '',
          initial: true,
          sessionProfile: profile,
          identity: _identityForProfile(profile, last),
          readOnly: lastReadOnly,
        );
      }
      _listenForRequests(scope);
    } else {
      sessions.scope = scope;
      sessions.isKnownRunning = _knownRunning;
      final bots = _bots;
      if (bots != null) {
        bots.adoptScope(scope);
        bots.isKnownRunning = _knownRunning;
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final wasForeground = _foreground;
    // In sight while resumed or only covered (the notification shade).
    // Desktop windows can lose focus without being covered, so only a resumed
    // window counts as in sight there; otherwise turns finish silently.
    final desktop =
        defaultTargetPlatform == TargetPlatform.linux ||
        defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.windows;
    _foreground =
        state == AppLifecycleState.resumed ||
        (!desktop && state == AppLifecycleState.inactive);
    final chat = _chat;
    if (!_foreground && wasForeground && chat != null) {
      // Out of sight: what arrives from now on is news when the user is back.
      _sessions?.markRead(chat.storedId, running: chat.running);
      _sessions?.currentId = null;
    }
    // Pause socket-driven session list refreshes while backgrounded.
    _sessions?.paused = !_foreground;
    _bots?.paused = !_foreground;
    if (!_foreground && wasForeground) {
      // A question that came in while in sight still needs its notification
      // now that the app isn't — if the server still waits on it.
      unawaited(_notifyOpenOnBackground(NgScope.of(context)));
    }
    if (_foreground && !wasForeground) {
      _lifecycleTurn++;
      _cancelAttention();
      // Catch the open chat up on what the socket may have missed, and drop
      // questions another device answered meanwhile (the needs-you mark).
      chat?.resync();
      unawaited(NgScope.of(context).gateway.revalidateOpenRequests());
    }
    if (_foreground) {
      _sessions?.currentId = chat?.storedId;
      final scope = NgScope.of(context);
      if (!scope.gateway.state.isConnected) scope.gateway.retry();
      unawaited(_sessions?.refresh());
      unawaited(_bots?.refresh());
    }
  }

  static String _cacheKey(String id, String? profile) {
    final p = profile?.trim();
    return p == null || p.isEmpty ? id : '$p\u0000$id';
  }

  /// Keep the parked set bounded without killing a chat whose first send is
  /// still in flight. Running controllers are never evicted: disposing one
  /// mid-send sets `_disposed` and drops the message. They become evictable
  /// once their turn ends.
  void _evictParked() {
    while (_cache.length > _maxCached) {
      String? victim;
      for (final key in _cache.keys) {
        final candidate = _cache[key];
        if (candidate == null || identical(candidate, _chat)) continue;
        if (!candidate.running) {
          victim = key;
          break;
        }
      }
      if (victim == null) return;
      final evicted = _cache.remove(victim);
      if (evicted != null) {
        // A tab may still point at this parked controller. Clear that first,
        // otherwise selecting or closing the tab would touch (or dispose) a
        // controller that is already gone.
        for (final tab in _tabs) {
          if (identical(tab.controller, evicted)) tab.controller = null;
        }
        evicted.dispose();
      }
    }
  }

  _NgTab? _restoreTabs(NgScope scope) {
    final raw = NextGenPreferences.tabsJson(scope.prefs, scope.connection.id);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return null;
      final seenKeys = <String>{};
      final seenCanonical = <String>{};
      final knownProfiles = cachedNgProfiles(scope);
      for (final entry in decoded) {
        final tab = _NgTab.fromJson(entry);
        if (tab == null) continue;
        if (tab.profile != null &&
            knownProfiles != null &&
            !knownProfiles.contains(tab.profile)) {
          // The profile was removed on the gateway; reopening it would fail.
          continue;
        }
        if (!seenKeys.add(tab.key)) continue;
        final canonical = tab.canonicalKey;
        if (canonical != null && !seenCanonical.add(canonical)) continue;
        _tabs.add(tab);
      }
    } on FormatException {
      return null;
    }
    if (_tabs.isEmpty) return null;
    final saved = NextGenPreferences.activeTabKey(
      scope.prefs,
      scope.connection.id,
    );
    final active = _tabs.firstWhere(
      (tab) => tab.key == saved,
      orElse: () => _tabs.first,
    );
    _activeTabKey = active.key;
    return active;
  }

  void _persistTabs(NgScope scope) {
    if (!_isDesktopPlatform) return;
    unawaited(
      NextGenPreferences.setTabsJson(
        scope.prefs,
        scope.connection.id,
        jsonEncode(_tabs.map((tab) => tab.toJson()).toList()),
      ),
    );
    unawaited(
      NextGenPreferences.setActiveTabKey(
        scope.prefs,
        scope.connection.id,
        _activeTabKey,
      ),
    );
  }

  NgChatIdentity? _identityForTab(_NgTab tab) {
    if (tab.botName == null && tab.profile == null) return null;
    final live = _identityForProfile(tab.profile, tab.id);
    if (live != null) return live;
    if (tab.botName == null) return null;
    return NgChatIdentity(
      profileName: tab.profile,
      botName: tab.botName,
      botDescription: tab.botDescription,
    );
  }

  /// Finds or creates the tab a chat open belongs to and brings it forward.
  _NgTab _noteTab({
    String? tabKey,
    String? id,
    String? profile,
    String title = '',
    String? workingDirectory,
    NgChatIdentity? identity,
    bool readOnly = false,
    NgChatController? controller,
  }) {
    _NgTab? tab;
    if (tabKey != null) {
      for (final candidate in _tabs) {
        if (candidate.key == tabKey) {
          tab = candidate;
          break;
        }
      }
    }
    final canonical = id == null ? null : '${profile ?? ''}\u0000$id';
    if (tab == null && canonical != null) {
      for (final candidate in _tabs) {
        if (candidate.canonicalKey == canonical) {
          tab = candidate;
          break;
        }
      }
    }
    if (tab == null) {
      tab = _NgTab(
        key:
            canonical ??
            'draft\u0000${DateTime.now().microsecondsSinceEpoch}\u0000${_draftSeq++}',
        id: id,
        profile: profile,
        readOnly: readOnly,
      );
      _tabs.add(tab);
    }
    if (id != null) tab.id = id;
    if (profile != null) tab.profile = profile;
    tab.readOnly = readOnly;
    if (title.isNotEmpty) tab.title = title;
    if (workingDirectory != null) tab.workingDirectory = workingDirectory;
    if (identity != null && identity.isBot) {
      tab.botName = identity.botName;
      tab.botDescription = identity.botDescription;
    }
    if (controller != null) tab.controller = controller;
    _activeTabKey = tab.key;
    return tab;
  }

  /// A draft tab's first send creates the session: move the tab to the real
  /// id so it survives a restart and cannot collide with another open.
  void _rekeyTab(_NgTab tab, String stored, String? profile) {
    if (stored.isEmpty) return;
    final canonical = '${profile ?? ''}\u0000$stored';
    if (tab.canonicalKey == canonical) {
      tab.id = stored;
      return;
    }
    final wasActive = _activeTabKey == tab.key;
    for (final other in _tabs) {
      if (!identical(other, tab) && other.canonicalKey == canonical) {
        final replaced = other.controller;
        if (replaced != null &&
            !identical(replaced, tab.controller) &&
            !identical(replaced, _chat)) {
          _cache.removeWhere((_, value) => identical(value, replaced));
          replaced.dispose();
        }
        other.controller = tab.controller;
        if (other.title.trim().isEmpty) other.title = tab.title;
        other.workingDirectory ??= tab.workingDirectory;
        _tabs.remove(tab);
        if (wasActive) _activeTabKey = other.key;
        return;
      }
    }
    tab
      ..id = stored
      ..profile = profile
      ..key = canonical;
    if (wasActive) _activeTabKey = tab.key;
  }

  void _syncActiveTabTitle() {
    if (!_isDesktopPlatform) return;
    final chat = _chat;
    if (chat == null || chat.title.trim().isEmpty) return;
    final active = _tabs.where((tab) => tab.key == _activeTabKey).firstOrNull;
    if (active == null || active.botName != null) return;
    if (active.title == chat.title) return;
    active.title = chat.title;
    _persistTabs(NgScope.of(context));
  }

  void _selectTab(_NgTab tab) {
    if (tab.key == _activeTabKey && identical(tab.controller, _chat)) return;
    _activeTabKey = tab.key;
    final identity = _identityForTab(tab);
    if (tab.id == null) {
      final controller = tab.controller;
      if (controller != null && identical(controller, _chat)) return;
      _openId(
        null,
        tab.title,
        sessionProfile: tab.profile,
        identity: identity,
        workingDirectory: tab.workingDirectory,
        readOnly: tab.readOnly,
        tabKey: tab.key,
        reuse: controller,
      );
      return;
    }
    _openId(
      tab.id,
      tab.title,
      sessionProfile: tab.profile,
      identity: identity,
      workingDirectory: tab.workingDirectory,
      readOnly: tab.readOnly,
      tabKey: tab.key,
      reuse: tab.controller,
    );
  }

  void _closeTab(_NgTab tab) {
    final index = _tabs.indexOf(tab);
    if (index < 0) return;
    final wasActive = _activeTabKey == tab.key;
    final scope = NgScope.of(context);
    _tabs.removeAt(index);
    if (wasActive) {
      final old = _chat;
      if (_tabs.isEmpty) {
        _activeTabKey = null;
        _openId(null, '');
      } else {
        final next = _tabs[math.min(index, _tabs.length - 1)];
        _activeTabKey = next.key;
        _selectTab(next);
      }
      if (old != null && !identical(old, _chat)) {
        _cache.removeWhere((_, value) => identical(value, old));
        old.dispose();
      }
    } else {
      final parked = tab.controller;
      if (parked != null && !identical(parked, _chat)) {
        _cache.removeWhere((_, value) => identical(value, parked));
        parked.dispose();
      }
    }
    _persistTabs(scope);
    setState(() {});
  }

  void _openId(
    String? id,
    String title, {
    bool initial = false,
    String? workingDirectory,
    String? sessionProfile,
    NgChatIdentity? identity,
    bool readOnly = false,
    String? tabKey,
    NgChatController? reuse,
  }) {
    final scope = NgScope.of(context);
    final old = _chat;
    final tab = _isDesktopPlatform
        ? _noteTab(
            tabKey: tabKey,
            id: id,
            profile: sessionProfile,
            title: title,
            workingDirectory: workingDirectory,
            identity: identity,
            readOnly: readOnly,
            controller: reuse,
          )
        : null;

    // Try the LRU cache first: reuse the parsed transcript, just resync. A bot
    // chat on another profile is a different chat from an ordinary one with
    // the same stored id, so the profile is part of the key.
    final cacheKey = id == null ? null : _cacheKey(id, sessionProfile);
    // Only a bot chat is a bot; a normal chat on another profile must not
    // clear that bot's unread mark or otherwise register as the active bot.
    _bots?.setActiveBot(identity?.isBot == true ? sessionProfile : null);
    NgChatController? cached;
    if (reuse != null) {
      _cache.removeWhere((_, value) => identical(value, reuse));
    } else if (cacheKey != null && _cache.containsKey(cacheKey)) {
      cached = _cache.remove(cacheKey);
    }

    late final NgChatController chat;
    if (reuse != null) {
      chat = reuse;
      if (chat.title.trim().isEmpty && title.isNotEmpty) chat.title = title;
    } else if (cached != null) {
      chat = cached;
      // Update the title in case it changed while parked.
      if (title.isNotEmpty) chat.title = title;
    } else {
      chat = NgChatController(
        scope.gateway,
        sessionId: id,
        sessionProfile: sessionProfile,
        identity: identity,
        title: title,
        readOnly: readOnly,
        workingDirectory: workingDirectory,
        onCreated: (stored) {
          unawaited(
            NextGenPreferences.setLastSession(
              scope.prefs,
              scope.connection.id,
              stored,
              profile: sessionProfile,
              readOnly: readOnly,
            ),
          );
          if (identical(_chat, chat)) _sessions?.currentId = stored;
          // Move into the cache under the new stored id. A chat parked under
          // a draft key while its first send was still creating the session
          // must not stay reachable through that stale key. The chat on
          // screen stays out of the cache so eviction cannot dispose it.
          if (stored.isNotEmpty) {
            _cache.removeWhere((_, value) => identical(value, chat));
            if (!identical(_chat, chat)) {
              _cache[_cacheKey(stored, sessionProfile)] = chat;
            }
          }
          if (tab != null && _tabs.contains(tab)) {
            _rekeyTab(tab, stored, sessionProfile);
            _persistTabs(scope);
            if (mounted) setState(() {});
          }
          unawaited(_sessions?.refresh());
        },
        onTurnFinished: () => _turnFinished(chat),
      );
    }
    if (tab != null) tab.controller = chat;
    chat.setReadOnly(readOnly);

    // Leaving a chat counts as having seen it so far; one left mid-turn shows
    // unread when its reply lands.
    _sessions?.markRead(old?.storedId, running: old?.running ?? false);
    _sessions?.currentId = id;
    if (id != null) _sessions?.markRead(id);
    old?.removeListener(_onChatChanged);
    chat.addListener(_onChatChanged);
    _chatWasRunning = false;
    nextGenTurnActive.value = false;
    if (initial) {
      _chat = chat;
    } else {
      setState(() => _chat = chat);
    }
    _cache.removeWhere((_, value) => identical(value, chat));

    // Park the old controller in the LRU cache instead of disposing it.
    if (old != null && !identical(old, chat)) {
      final oldId = old.storedId;
      if (oldId != null && oldId.isNotEmpty) {
        _cache[_cacheKey(oldId, old.sessionProfile)] = old;
        _evictParked();
      } else {
        // A brand-new chat still creating its session (or waiting on the
        // first reply) has no stored id yet. Disposing it here would set
        // `_disposed` mid-send and drop the message, so park it under a
        // draft key; `onCreated` later moves it to the real id. Unsent blank
        // chats are parked too, so switching tabs can return to them.
        _cache['draft\u0000${_draftSeq++}'] = old;
        _evictParked();
      }
    }

    if (cached != null || reuse != null) {
      // Cached transcript is already parsed; just catch up on missed events.
      chat.resync();
    } else {
      unawaited(chat.open());
    }
    _syncActiveTabTitle();
    _persistTabs(scope);
    // Remember both the chat and the profile it lives on, so a bot or
    // other-profile chat reopens in the right place. A blank own-profile chat
    // has nothing to reopen, so it still drops the stale id.
    if (id != null) {
      unawaited(
        NextGenPreferences.setLastSession(
          scope.prefs,
          scope.connection.id,
          id,
          profile: sessionProfile,
          readOnly: readOnly,
        ),
      );
    } else if (sessionProfile == null) {
      unawaited(
        NextGenPreferences.setLastSession(
          scope.prefs,
          scope.connection.id,
          null,
        ),
      );
    }
  }

  // ── Notifications (Kyllene's ChatNotifier) ──────────────────────────
  //
  // Out of sight: a heads-up for every approval, question or secret the agent
  // waits on (approvals with Allow once / Deny buttons), and the open chat's
  // reply when its turn ends. Each comes down once answered, when a new turn
  // starts in that chat, or when the app is back in sight. While the open
  // chat's turn runs, the app root keeps the process up (foreground service)
  // so the socket survives the background.

  StreamSubscription<NgServerRequest>? _requestSub;
  StreamSubscription<String>? _withdrawnSub;
  NextGenGateway? _watchedGateway;

  /// Requests posted, by request id: what to cancel once each is gone.
  final Map<String, ({HermesNotificationKind kind, String? sessionId})>
  _postedRequests = {};

  /// Every request already notified (most recent last). Each one alerts at
  /// most once: coming back in sight takes it down, and leaving again must not
  /// post it anew.
  final LinkedHashSet<String> _notifiedRequests = LinkedHashSet();
  static const _maxNotifiedRequests = 256;

  /// Bumped on every trip out of and back into sight, so a background
  /// re-check that finishes after the app came back posts nothing.
  int _lifecycleTurn = 0;

  Future<void> _notifyOpenOnBackground(NgScope scope) async {
    final turn = ++_lifecycleTurn;
    // The socket only hears that a request was answered when the gateway says
    // so; ask it which are still open before posting any of them.
    await scope.gateway.revalidateOpenRequests();
    if (!mounted || _foreground || turn != _lifecycleTurn) return;
    for (final raw in scope.gateway.openRequests.values.toList()) {
      await _notifyRequest(scope, raw);
    }
  }

  /// Chats whose reply notification is up.
  final Set<String> _postedReplies = {};

  static const _replyTurnId = 'nextgen-reply';

  void _listenForRequests(NgScope scope) {
    _requestSub?.cancel();
    _requestSub = scope.gateway.serverRequests.listen(
      (raw) => unawaited(_notifyRequest(scope, raw)),
    );
    // Answered here or elsewhere, withdrawn, or found settled by the server:
    // its notification comes down. A dropped socket alone settles nothing.
    _withdrawnSub?.cancel();
    _withdrawnSub = scope.gateway.withdrawnRequests.listen(_cancelRequest);
    _watchedGateway?.removeListener(_onGatewayChanged);
    _watchedGateway = scope.gateway..addListener(_onGatewayChanged);
  }

  String? _storedFor(NgScope scope, String? runtime) => runtime == null
      ? _chat?.storedId
      : scope.gateway.storedIdFor(runtime) ?? runtime;

  /// The profile a stored chat lives on, when this app has it loaded. An
  /// approval tap must reopen the same profile's chat, not the default one.
  String? _profileForStored(String? stored) {
    if (stored == null) return null;
    final active = _chat;
    if (active != null && active.storedId == stored) {
      return active.sessionProfile;
    }
    for (final chat in _cache.values) {
      if (chat.storedId == stored) return chat.sessionProfile;
    }
    // The request may belong to a chat that was never opened here; its row
    // still names the profile that owns it.
    for (final session in _sessions?.sessions ?? const <Session>[]) {
      if (session.id == stored) return _profileOf(session);
    }
    return null;
  }

  /// The bot identity a profile-named chat shows in its header, when the bot
  /// list is already loaded. Opening still works without it.
  NgChatIdentity? _identityForProfile(String? profile, String? sessionId) {
    final bot = _bots?.botForCanonical(profile, sessionId);
    if (bot == null || profile == null) return null;
    return NgChatIdentity(
      profileName: profile,
      botName: bot.title.isNotEmpty ? bot.title : bot.name,
      botDescription: bot.description,
      avatarBytes: _bots?.avatarBytes(profile),
    );
  }

  Future<void> _notifyRequest(NgScope scope, NgServerRequest raw) async {
    if (_foreground || !mounted) return;
    if (_postedRequests.containsKey(raw.id)) return;
    if (_notifiedRequests.contains(raw.id)) return;
    // Answered elsewhere or withdrawn already: nothing to ask about.
    if (!scope.gateway.openRequests.containsKey(raw.id)) return;
    final input = NgInputRequest.parse(raw);
    if (input == null) return;
    _notifiedRequests.add(raw.id);
    while (_notifiedRequests.length > _maxNotifiedRequests) {
      _notifiedRequests.remove(_notifiedRequests.first);
    }
    final stored = _storedFor(scope, raw.sessionId);
    final storedProfile = _profileForStored(stored);
    final approval = input.kind == NgRequestKind.approval;
    final kind = approval
        ? HermesNotificationKind.approval
        : HermesNotificationKind.input;
    final posted = await TurnNotificationService.shared.showKind(
      kind: kind,
      title: input.title,
      body: input.body.isNotEmpty
          ? input.body
          : (input.command ?? ngL.ng_hermes_is_waiting_for_you),
      eventId: raw.id,
      sessionId: stored,
      connectionId: scope.connection.id,
      actions: approval
          ? [
              TurnNotificationAction(id: 'approve', label: ngL.ng_allow_once),
              TurnNotificationAction(id: 'reject', label: ngL.ng_deny),
            ]
          : const [],
      payload: jsonEncode({
        'connectionId': scope.connection.id,
        'sessionId': stored,
        'requestId': raw.id,
        'sessionProfile': ?storedProfile,
      }),
    );
    if (!posted) return;
    _postedRequests[raw.id] = (kind: kind, sessionId: stored);
    // Settled while the notification was being posted.
    if (!mounted || !scope.gateway.awaitsAnswer(raw.id)) {
      _cancelRequest(raw.id);
    }
  }

  /// A request redelivered after a reconnect may be the one an approval
  /// button is waiting for.
  void _onGatewayChanged() => _answerPending();

  void _cancelRequest(String id) {
    final posted = _postedRequests.remove(id);
    if (posted == null || !mounted) return;
    unawaited(
      TurnNotificationService.shared.cancelKind(
        kind: posted.kind,
        eventId: id,
        sessionId: posted.sessionId,
        connectionId: NgScope.of(context).connection.id,
      ),
    );
  }

  void _cancelReply(String storedId) {
    if (!_postedReplies.remove(storedId) || !mounted) return;
    unawaited(
      TurnNotificationService.shared.cancelTurnCompleted(
        _replyTurnId,
        sessionId: storedId,
        connectionId: NgScope.of(context).connection.id,
      ),
    );
  }

  /// Back in sight: what was posted is on screen now.
  void _cancelAttention() {
    for (final id in _postedRequests.keys.toList()) {
      _cancelRequest(id);
    }
    for (final id in _postedReplies.toList()) {
      _cancelReply(id);
    }
  }

  // An approval button pressed, answered on this socket once the request is
  // there (it is redelivered when the socket comes back).
  NgNotificationAnswer? _pendingAnswer;
  Timer? _pendingAnswerTimeout;

  void _onNotificationAnswer() {
    final answer = nextGenNotificationAnswer.value;
    if (answer == null || !mounted) return;
    if (answer.connectionId != NgScope.of(context).connection.id) return;
    nextGenNotificationAnswer.value = null;
    _pendingAnswer = answer;
    _pendingAnswerTimeout?.cancel();
    _pendingAnswerTimeout = Timer(
      const Duration(seconds: 30),
      () => _pendingAnswer = null,
    );
    _answerPending();
  }

  void _answerPending() {
    final answer = _pendingAnswer;
    final gateway = _watchedGateway;
    if (answer == null || gateway == null) return;
    final request = gateway.openRequests[answer.requestId];
    if (request == null) return;
    _pendingAnswer = null;
    _pendingAnswerTimeout?.cancel();
    request.raw.respond({'choice': answer.choice});
    gateway.forgetRequest(answer.requestId);
    _chat?.forgetRequest(answer.requestId);
    _cancelRequest(answer.requestId);
  }

  bool _chatWasRunning = false;

  void _onChatChanged() {
    final chat = _chat;
    if (chat == null) return;
    if (chat.running && !_chatWasRunning) {
      final stored = chat.storedId;
      if (stored != null) _cancelReply(stored);
    }
    if (chat.running != _chatWasRunning) {
      _sessions?.poke();
      _bots?.poke();
    }
    _chatWasRunning = chat.running;
    nextGenTurnActive.value = chat.running;
    _syncActiveTabTitle();
  }

  void _turnFinished(NgChatController chat) {
    // Clear the sidebar's spinner before the list refresh lands.
    _sessions?.poke();
    _bots?.poke();
    unawaited(_sessions?.refresh());
    if (!mounted) return;
    final label = chat.title.isEmpty ? ngL.ng_hermes_replied : chat.title;
    if (_foreground) {
      TurnNotificationService.recordAttempt(
        'reply',
        label,
        'skipped',
        'Ares was on screen',
      );
      return;
    }
    if (chat.lastTurnInterrupted) {
      TurnNotificationService.recordAttempt(
        'reply',
        label,
        'skipped',
        'the turn was stopped',
      );
      return;
    }
    final stored = chat.storedId;
    final reply = chat.items.whereType<NgAssistantItem>().lastOrNull;
    var text = reply?.text.trim() ?? '';
    final failed = chat.lastTurnFailed;
    if (failed && (chat.error?.isNotEmpty ?? false)) text = chat.error!;
    final identity = chat.identity;
    final botName = identity?.isBot == true ? identity!.botName!.trim() : '';
    final botAvatar =
        identity?.avatarBytes ??
        (identity?.profileName == null
            ? null
            : _bots?.avatarBytes(identity!.profileName!));
    final title = botName.isNotEmpty
        ? botName
        : (chat.title.isEmpty ? ngL.ng_hermes_replied : chat.title);
    final body = text.isEmpty
        ? (failed ? ngL.ng_the_turn_failed : ngL.ng_the_turn_finished)
        : text.length > 180
        ? '${text.substring(0, 180)}…'
        : text;
    final scope = NgScope.of(context);
    final connectionId = chat.gateway.connection.id;
    final botChannel = botName.isEmpty
        ? null
        : _botChannel(identity!.profileName ?? botName, botName);
    final conversation =
        identical(chat.gateway, scope.gateway) &&
            ConnectionMutationBarrier.isCurrent(
              connectionId,
              _notificationMutation,
            ) &&
            text.isNotEmpty
        ? TurnNotificationService.conversationTarget(
            scope.connManager,
            chat.gateway.connection,
            stored,
            sessionProfile: chat.sessionProfile,
          )
        : null;
    final notifications = TurnNotificationService.shared;
    unawaited(
      failed
          ? notifications.showTurnFailed(
              title: title,
              turnSummary: body,
              turnId: _replyTurnId,
              sessionId: stored,
              connectionId: connectionId,
              sessionProfile: chat.sessionProfile,
            )
          : notifications.showTurnCompleted(
              title: title,
              turnSummary: body,
              turnId: _replyTurnId,
              sessionId: stored,
              connectionId: connectionId,
              sessionProfile: chat.sessionProfile,
              conversation: conversation,
              channel: botChannel,
              senderName: botName.isEmpty ? null : botName,
              senderAvatar: botAvatar,
            ),
    );
    if (stored != null) _postedReplies.add(stored);
  }

  TurnNotificationChannel? _botChannel(String key, String name) {
    final clean = key.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    if (clean.isEmpty) return null;
    final bounded = clean.length > 48 ? clean.substring(0, 48) : clean;
    return TurnNotificationChannel(
      id: 'hermes_bot_$bounded',
      name: name,
      description: 'Notifications from $name',
    );
  }

  void _onBack(bool didPop) {
    if (didPop) return;
    final scaffold = _scaffold.currentState;
    if (scaffold == null) return;
    if (scaffold.isEndDrawerOpen) {
      scaffold.closeEndDrawer();
    } else if (scaffold.isDrawerOpen) {
      // Back dismisses the open sidebar; it must not leave the app. The
      // drawer's local-history entry is cleared by the close animation.
      scaffold.closeDrawer();
    } else if (!NgSlashSuggestions.dismissForBack()) {
      // (An open `/` suggestions box takes Back first.)
      scaffold.openDrawer();
    }
  }

  /// The profile a row lives on, or null when it is the connection's own.
  /// Passing the connection's profile as a bot-style override would give the
  /// same chat a second controller cache entry and skip last-session restore.
  String? _profileOf(Session s) {
    final profile = _sessions?.profileOf(s);
    if (profile == null) return null;
    final own = NgScope.of(context).connection.gatewayProfile?.trim();
    // The gateway stores its system-default profile as `default`; a chat
    // tagged with it is an ordinary chat, not another profile.
    final ownName = (own == null || own.isEmpty) ? 'default' : own;
    return profile == ownName ? null : profile;
  }

  /// The live turn state for a chat this app has loaded, so the sidebar can
  /// stop a spinner the moment a turn finishes. Null when never loaded here.
  bool? _knownRunning(String id) {
    final active = _chat;
    if (active != null && active.storedId == id) return active.running;
    for (final c in _cache.values) {
      if (c.storedId == id) return c.running;
    }
    return null;
  }

  void _open(Session s) {
    _scaffold.currentState?.closeDrawer();
    final profile = _profileOf(s);
    if (s.id == _chat?.storedId && profile == _chat?.sessionProfile) return;
    _openId(
      s.id,
      ngSessionTitle(s),
      sessionProfile: profile,
      readOnly: isKanbanSession(s),
    );
  }

  void _newChat() => unawaited(_pickNewChatProfile());

  Future<void> _pickNewChatProfile() async {
    final choice = await showNgNewChatProfilePicker(
      context,
      currentProfile: _chat?.sessionProfile,
    );
    if (!mounted || choice == null) return;
    _newChatOn(choice.profile);
  }

  /// Starts a blank chat on [profile]'s store (null = this connection's own).
  void _newChatOn(String? profile) {
    _scaffold.currentState?.closeDrawer();
    final own = NgScope.of(context).connection.gatewayProfile;
    final target = (profile == null || profile == own) ? null : profile;
    // After picking profile A, returning to the server default is a real
    // switch: the blank chat on A must not swallow it.
    final active = _chat;
    if (active != null &&
        ngIsRedundantBlankNewChat(
          targetProfile: target,
          currentProfile: active.sessionProfile,
          isNew: active.isNew,
          empty: active.items.isEmpty,
          noWorkingDirectory: active.workingDirectory == null,
          ownProfile: own,
        )) {
      return;
    }
    _openId(null, '', sessionProfile: target);
  }

  void _newProjectChat(HermesProject project) {
    // Never let a stale/folderless Project silently become an unassigned chat.
    final cwd = project.workingDirectory;
    if (cwd == null || cwd.trim().isEmpty) return;
    _scaffold.currentState?.closeDrawer();
    _openId(null, '', workingDirectory: cwd);
  }

  Future<void> _newGroupChat() async {
    _scaffold.currentState?.closeDrawer();
    final bots = _bots;
    if (bots == null) return;
    final roomId = await showNgGroupCreateSheet(context, model: bots);
    if (!mounted || roomId == null) return;
    NgGroupChat? created;
    for (final group in bots.groups) {
      if (group.roomId == roomId ||
          group.id == roomId ||
          group.id == 'canonical:$roomId') {
        created = group;
        break;
      }
    }
    if (created == null) {
      ngToast(context, ngL.ng_try_again);
      return;
    }
    _openGroup(created);
  }

  void _toggleSidebar() {
    final prefs = NgScope.of(context).prefs;
    final next = !NextGenPreferences.sidebarCollapsed(prefs);
    unawaited(
      NextGenPreferences.setSidebarCollapsed(prefs, next).then((_) {
        if (mounted) setState(() {});
      }),
    );
  }

  void _go(NgDestination d) {
    _scaffold.currentState?.closeEndDrawer();
    _scaffold.currentState?.closeDrawer();
    if (d == NgDestination.settings &&
        MediaQuery.sizeOf(context).width >= 1000) {
      unawaited(_showSettingsWindow());
      return;
    }
    if (d == NgDestination.more && MediaQuery.sizeOf(context).width >= 1000) {
      unawaited(_showMoreWindow());
      return;
    }
    final Widget page = switch (d) {
      NgDestination.scheduled => NgScheduledPage(onOpenSession: _open),
      NgDestination.kanban => const NgKanbanPage(),
      NgDestination.insights => const NgInsightsPage(),
      NgDestination.artifacts => NgArtifactsPage(
        sessions: _sessions!,
        onOpenSession: _open,
      ),
      NgDestination.capabilities => const NgCapabilitiesPage(),
      NgDestination.pets => const NgPetsPage(),
      NgDestination.archived => NgArchivedPage(onOpenSession: _open),
      NgDestination.more => NgMorePage(
        onOpenSession: _open,
        onNewProjectChat: _newProjectChat,
      ),
      NgDestination.settings => const NgSettingsPage(),
    };
    Navigator.of(context).push(_desktopPageRoute(page));
  }

  /// Settings rides in a floating right-docked window on desktop instead of a
  /// full-screen page, so chat and tabs stay visible behind it.
  Future<void> _showSettingsWindow() {
    final size = MediaQuery.sizeOf(context);
    final width = math.min(1080.0, size.width - 72);
    final scrim = NgColors.of(context).scrim;
    return showGeneralDialog<void>(
      context: context,
      useRootNavigator: false,
      barrierDismissible: true,
      barrierLabel: ngL.ng_settings,
      barrierColor: scrim.withValues(alpha: 0.38),
      transitionDuration: const Duration(milliseconds: 180),
      pageBuilder: (dialogContext, _, _) {
        final dc = NgColors.of(dialogContext);
        void close() => Navigator.of(dialogContext).maybePop();
        return Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(0, 16, 16, 16),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: width,
                maxHeight: size.height - 32,
              ),
              child: Focus(
                autofocus: true,
                child: CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.escape): close,
                  },
                  child: Material(
                    color: dc.background,
                    elevation: 28,
                    shadowColor: dc.scrim.withValues(alpha: 0.5),
                    clipBehavior: Clip.antiAlias,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18),
                      side: BorderSide(color: dc.stroke),
                    ),
                    child: Column(
                      children: [
                        SizedBox(
                          height: 52,
                          child: Padding(
                            padding: const EdgeInsets.only(left: 20, right: 8),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.settings_outlined,
                                  size: 20,
                                  color: dc.accentText,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    ngL.ng_settings,
                                    style: NgType.heading.copyWith(
                                      color: dc.text,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  key: const Key('ng-settings-window-close'),
                                  tooltip: ngL.close,
                                  onPressed: close,
                                  icon: const Icon(Icons.close, size: 20),
                                ),
                              ],
                            ),
                          ),
                        ),
                        Divider(height: 1, color: dc.stroke),
                        const Expanded(child: NgSettingsPage(floating: true)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
      transitionBuilder: (_, animation, _, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        return FadeTransition(
          opacity: curved,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0.06, 0),
              end: Offset.zero,
            ).animate(curved),
            child: child,
          ),
        );
      },
    );
  }

  /// More rides in a floating right-docked window on desktop, with child
  /// screens pushed inside the same window so the chat stays visible behind it.
  Future<void> _showMoreWindow() => _showNgDockedWindow(
    title: ngL.ng_more,
    icon: Icons.apps,
    closeKey: const Key('ng-more-window-close'),
    barrierLabel: ngL.ng_more,
    width: 980,
    child: Navigator(
      key: const ValueKey('ng-more-window-navigator'),
      onGenerateRoute: (_) => MaterialPageRoute<void>(
        builder: (_) => NgMorePage(
          floating: true,
          onOpenSession: (session) {
            Navigator.of(context).maybePop();
            _open(session);
          },
          onNewProjectChat: _newProjectChat,
        ),
      ),
    ),
  );

  /// Shared chrome for right-docked desktop panels.
  Future<void> _showNgDockedWindow({
    required String title,
    required IconData icon,
    required Widget child,
    required Key closeKey,
    required String barrierLabel,
    required double width,
  }) {
    final size = MediaQuery.sizeOf(context);
    final maxWidth = math.max(320.0, math.min(width, size.width - 72));
    final scrim = NgColors.of(context).scrim;
    return showGeneralDialog<void>(
      context: context,
      useRootNavigator: false,
      barrierDismissible: true,
      barrierLabel: barrierLabel,
      barrierColor: scrim.withValues(alpha: 0.38),
      transitionDuration: const Duration(milliseconds: 180),
      pageBuilder: (dialogContext, _, _) {
        final dc = NgColors.of(dialogContext);
        void close() => Navigator.of(dialogContext).maybePop();
        return Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(0, 16, 16, 16),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: maxWidth,
                maxHeight: size.height - 32,
              ),
              child: Focus(
                autofocus: true,
                child: CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.escape): close,
                  },
                  child: Material(
                    color: dc.background,
                    elevation: 28,
                    shadowColor: dc.scrim.withValues(alpha: 0.5),
                    clipBehavior: Clip.antiAlias,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18),
                      side: BorderSide(color: dc.stroke),
                    ),
                    child: Column(
                      children: [
                        SizedBox(
                          height: 52,
                          child: Padding(
                            padding: const EdgeInsets.only(left: 20, right: 8),
                            child: Row(
                              children: [
                                Icon(icon, size: 20, color: dc.accentText),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    title,
                                    style: NgType.heading.copyWith(
                                      color: dc.text,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  key: closeKey,
                                  tooltip: ngL.close,
                                  onPressed: close,
                                  icon: const Icon(Icons.close, size: 20),
                                ),
                              ],
                            ),
                          ),
                        ),
                        Divider(height: 1, color: dc.stroke),
                        Expanded(child: child),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
      transitionBuilder: (_, animation, _, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        return FadeTransition(
          opacity: curved,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0.06, 0),
              end: Offset.zero,
            ).animate(curved),
            child: child,
          ),
        );
      },
    );
  }

  /// A quiet fade instead of the mobile slide-up page transition.
  Route<void> _desktopPageRoute(Widget page) => PageRouteBuilder<void>(
    transitionDuration: const Duration(milliseconds: 160),
    reverseTransitionDuration: const Duration(milliseconds: 120),
    pageBuilder: (context, _, _) => CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () {
          final nav = Navigator.of(context);
          if (nav.canPop()) nav.pop();
        },
      },
      child: Focus(autofocus: true, child: page),
    ),
    transitionsBuilder: (_, animation, _, child) => FadeTransition(
      opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
      child: child,
    ),
  );

  void _openBot(NgBot bot) {
    _scaffold.currentState?.closeDrawer();
    final identity = NgChatIdentity(
      profileName: bot.name,
      botName: bot.title,
      botDescription: bot.description,
      avatarBytes: _bots?.avatarBytes(bot.name),
    );
    final id = bot.sessionId;
    if (id == null || id.isEmpty) {
      // No canonical session yet: open an empty bot chat. Its first send
      // creates the hidden "Bot Chat" on the bot's own profile.
      _openId(null, '', sessionProfile: bot.name, identity: identity);
      return;
    }
    _openId(
      id,
      bot.sessionTitle ?? bot.title,
      sessionProfile: bot.name,
      identity: identity,
    );
  }

  void _openGroup(NgGroupChat group) {
    _scaffold.currentState?.closeDrawer();
    final controller = NgGroupChatController(
      gateway: NgScope.of(context).gateway,
      group: group,
      memberSessions: group.sessionIds,
    );
    unawaited(controller.load());
    if (controller.isHosted) controller.startPolling();
    unawaited(
      Navigator.of(context)
          .push<void>(
            _desktopPageRoute(NgGroupChatPage(controller: controller)),
          )
          .whenComplete(() {
            controller.stopPolling();
            controller.dispose();
          }),
    );
  }

  String _tabTitle(_NgTab tab) {
    // A bot chat is titled by the bot itself, never by the gateway's generic
    // "Bot Chat" session title.
    final bot = tab.botName?.trim();
    if (bot != null && bot.isNotEmpty) return bot;
    if (tab.title.trim().isNotEmpty) return tab.title.trim();
    return ngL.ng_new_chat;
  }

  Widget _desktopTabBar(NgColors c) {
    return Container(
      height: 40,
      decoration: BoxDecoration(
        color: c.sidebar,
        border: Border(bottom: BorderSide(color: c.stroke)),
      ),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              controller: _tabScroll,
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final tab in _tabs)
                    DragTarget<_NgTab>(
                      onWillAcceptWithDetails: (details) => details.data != tab,
                      onAcceptWithDetails: (details) =>
                          _moveTab(details.data, tab),
                      builder: (context, candidate, rejected) {
                        final hovered = candidate.isNotEmpty;
                        final child = _desktopTab(
                          tab,
                          c,
                          active: tab.key == _activeTabKey,
                          dropTarget: hovered,
                        );
                        return Draggable<_NgTab>(
                          data: tab,
                          feedback: _tabDragFeedback(tab, c),
                          childWhenDragging: Opacity(
                            opacity: 0.35,
                            child: child,
                          ),
                          child: child,
                        );
                      },
                    ),
                ],
              ),
            ),
          ),
          IconButton(
            key: const Key('ng-tab-new'),
            tooltip: ngL.ng_new_chat,
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.add, size: 18),
            onPressed: _newChat,
          ),
          Container(width: 1, height: 18, color: c.stroke),
          IconButton(
            key: const Key('ng-tab-settings'),
            tooltip: ngL.ng_settings,
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.settings_outlined, size: 18),
            onPressed: () => _go(NgDestination.settings),
          ),
          const SizedBox(width: 4),
        ],
      ),
    );
  }

  Widget _tabDragFeedback(_NgTab tab, NgColors c) {
    return Material(
      color: Colors.transparent,
      child: Container(
        width: 200,
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        alignment: Alignment.centerLeft,
        decoration: BoxDecoration(
          color: c.background,
          border: Border.all(color: c.accent),
          boxShadow: [
            BoxShadow(color: c.scrim.withValues(alpha: 0.2), blurRadius: 12),
          ],
        ),
        child: Text(
          _tabTitle(tab),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: NgType.caption.copyWith(color: c.text),
        ),
      ),
    );
  }

  void _moveTab(_NgTab dragged, _NgTab target) {
    final from = _tabs.indexOf(dragged);
    final to = _tabs.indexOf(target);
    if (from < 0 || to < 0 || from == to) return;
    setState(() {
      final moved = _tabs.removeAt(from);
      _tabs.insert(to, moved);
    });
    _persistTabs(NgScope.of(context));
  }

  Widget _desktopTab(
    _NgTab tab,
    NgColors c, {
    required bool active,
    bool dropTarget = false,
  }) {
    final title = _tabTitle(tab);
    final avatar = tab.profile == null
        ? null
        : _bots?.avatarBytes(tab.profile!);
    return Container(
      width: 200,
      decoration: BoxDecoration(
        color: active ? c.background : Colors.transparent,
        border: Border(
          left: BorderSide(
            color: dropTarget ? c.accent : Colors.transparent,
            width: 2,
          ),
          right: BorderSide(color: c.stroke),
          bottom: BorderSide(
            color: active ? c.accent : Colors.transparent,
            width: 2,
          ),
        ),
      ),
      child: InkWell(
        key: ValueKey('ng-tab-${tab.key.replaceAll('\u0000', '|')}'),
        onTap: () => _selectTab(tab),
        child: Padding(
          padding: const EdgeInsets.only(left: 12, right: 4),
          child: Row(
            children: [
              if (tab.botName != null) ...[
                CircleAvatar(
                  radius: 8,
                  backgroundColor: c.accent.withValues(alpha: 0.14),
                  backgroundImage: avatar == null ? null : MemoryImage(avatar),
                  child: avatar == null
                      ? Icon(
                          Icons.smart_toy_outlined,
                          size: 11,
                          color: active ? c.accent : c.text3,
                        )
                      : null,
                ),
                const SizedBox(width: 6),
              ],
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: NgType.caption.copyWith(
                    color: active ? c.text : c.text3,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Tooltip(
                message: ngL.close,
                child: InkWell(
                  key: ValueKey(
                    'ng-tab-close-${tab.key.replaceAll('\u0000', '|')}',
                  ),
                  borderRadius: BorderRadius.circular(6),
                  onTap: () => _closeTab(tab),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(Icons.close, size: 14, color: c.text3),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final chat = _chat;
    final scope = NgScope.of(context);
    final prefs = scope.prefs;
    // A wide window shows the session list permanently instead of behind a
    // drawer; narrow windows keep the mobile shell untouched.
    final isDesktop = MediaQuery.sizeOf(context).width >= 1000;
    final c = NgColors.of(context);
    final collapsed = isDesktop && NextGenPreferences.sidebarCollapsed(prefs);
    // A permanent sidebar is always visible, so keep its live updates on the
    // short debounce the drawer uses while open.
    if (isDesktop) _sessions?.drawerOpen = true;

    void openDestinations() {
      if (isDesktop) {
        unawaited(showNgDestinationsMenu(context, onDestination: _go));
      } else {
        _scaffold.currentState?.openEndDrawer();
      }
    }

    Widget sessionsSidebar({required bool embedded}) => NgSessionsSidebar(
      model: _sessions!,
      bots: _bots!,
      currentSessionId: chat?.storedId,
      embedded: embedded,
      onOpen: _open,
      onNewChat: _newChatOn,
      onNewGroupChat: _newGroupChat,
      onDestination: _go,
      onOpenDestinations: openDestinations,
      onCollapse: isDesktop ? _toggleSidebar : null,
      onOpenBot: _openBot,
      onOpenGroup: _openGroup,
      selectedTab: _sidebarTab,
      onTabChanged: (tab) {
        setState(() => _sidebarTab = tab);
        unawaited(NextGenPreferences.setSidebarTabName(prefs, tab.name));
      },
    );

    Widget collapsedSidebar() => Container(
      width: 64,
      decoration: BoxDecoration(
        color: c.sidebar,
        border: Border(right: BorderSide(color: c.stroke)),
      ),
      child: Column(
        children: [
          const SizedBox(height: 14),
          IconButton(
            key: const Key('ng-expand-sidebar-button'),
            tooltip: 'Expand sidebar',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.keyboard_double_arrow_right, size: 20),
            onPressed: _toggleSidebar,
          ),
          const SizedBox(height: 10),
          IconButton(
            key: const Key('ng-collapsed-new-chat-button'),
            tooltip: ngL.ng_new_chat,
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.add_comment_outlined, size: 20),
            onPressed: _newChat,
          ),
          IconButton(
            key: const Key('ng-collapsed-destinations-button'),
            tooltip: ngL.ng_destinations,
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.apps, size: 20),
            onPressed: openDestinations,
          ),
          IconButton(
            key: const Key('ng-collapsed-settings-button'),
            tooltip: ngL.ng_settings,
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.settings_outlined, size: 20),
            onPressed: () => _go(NgDestination.settings),
          ),
        ],
      ),
    );

    // Build the pane directly instead of cross-fading two full chat pages.
    // An AnimatedSwitcher keeps the outgoing NgChatView alive while the new
    // one builds and lays out, doubling the per-switch cost. The ObjectKey
    // still gives each chat a fresh state (drafts, scroll position, readers).
    final chatBody = chat == null
        ? const SizedBox.shrink()
        : NgChatView(
            key: ObjectKey(chat),
            chat: chat,
            onOpenSidebar: isDesktop
                ? null
                : () => _scaffold.currentState?.openDrawer(),
            onOpenDestinations: openDestinations,
            sessions: _sessions,
            bots: _bots,
            onNewChat: _newChat,
          );

    // Ctrl+B opens the sessions drawer on narrow windows and closes it again;
    // on a wide window the list is already in place, so it does nothing.
    void toggleSessionsDrawer() {
      if (isDesktop) return;
      final scaffold = _scaffold.currentState;
      if (scaffold == null) return;
      if (scaffold.isDrawerOpen) {
        scaffold.closeDrawer();
      } else {
        scaffold.openDrawer();
      }
    }

    // Back opens the sidebar; back again with the sidebar open closes it.
    // Pushed pages (settings, scheduled...) still pop normally first.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) => _onBack(didPop),
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyN, control: true):
              _newChat,
          const SingleActivator(LogicalKeyboardKey.keyN, meta: true): _newChat,
          const SingleActivator(LogicalKeyboardKey.keyB, control: true):
              toggleSessionsDrawer,
          const SingleActivator(LogicalKeyboardKey.keyB, meta: true):
              toggleSessionsDrawer,
        },
        child: Scaffold(
          key: _scaffold,
          // Both sidebars open from their screen edge on narrow windows:
          // swipe right for chats, swipe left for destinations. A wide window
          // shows the chats permanently, so its edge drags are off.
          drawerEnableOpenDragGesture: !isDesktop,
          endDrawerEnableOpenDragGesture: !isDesktop,
          drawerEdgeDragWidth: 48,
          onDrawerChanged: (open) {
            _sessions?.drawerOpen = open;
            if (open) {
              unawaited(_sessions?.refresh());
              unawaited(_bots?.refresh());
            }
          },
          drawer: isDesktop ? null : sessionsSidebar(embedded: false),
          endDrawer: NgDestinationsSidebar(onDestination: _go),
          body: isDesktop
              ? Column(
                  children: [
                    _desktopTabBar(c),
                    Expanded(
                      child: Row(
                        children: [
                          if (collapsed)
                            collapsedSidebar()
                          else
                            SizedBox(
                              width: 330,
                              child: sessionsSidebar(embedded: true),
                            ),
                          VerticalDivider(
                            width: 1,
                            thickness: 1,
                            color: c.stroke,
                          ),
                          Expanded(child: chatBody),
                        ],
                      ),
                    ),
                  ],
                )
              : chatBody,
        ),
      ),
    );
  }
}
