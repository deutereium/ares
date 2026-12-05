// The NextGen sidebar (Kyllene's session drawer): search, shortcut tiles,
// pinned chats, All / Running / Needs you filters and the New Chat pill.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:hermes_android/core/l10n/l10n.dart';

import '../../core/models/session.dart';
import '../../core/services/dashboard_api_client.dart';
import '../../core/utils/session_sources.dart';
import '../data/artifacts_cache.dart';
import '../data/artifacts_index.dart';
import '../data/history_rows.dart';
import '../data/seen_chats.dart';
import '../theme/nextgen_theme.dart';
import 'nextgen_scope.dart';
import 'profile_switcher.dart';
import 'session_source_badge.dart';
import 'bots_pane.dart';
import 'widgets.dart';
import '../data/nextgen_bots.dart';
import '../nextgen_l10n.dart';
import '../nextgen_preferences.dart';

enum NgSidebarFilter { all, running, needsYou, crons, kanban }

/// Which session set a refresh reads. Normal chat view excludes machine runs;
/// the Crons and Kanban filters need the unfiltered transport and then keep
/// only their own source.
enum _NgSessionBrowse { chats, crons, kanban }

/// The two Desktop-style sidebar surfaces. Group chats live under Bots.
enum NgSidebarTab { sessions, bots }

/// How a chat row is highlighted, most urgent first: orange while the agent
/// waits on a question or approval, green when it finished with a reply
/// unread, blue while it runs with updates unread.
enum NgChatAttention { waiting, finished, updates, none }

enum NgDestination {
  scheduled,
  kanban,
  insights,
  artifacts,
  capabilities,
  pets,
  archived,
  more,
  settings,
}

/// Keeps a locally cached row when it is newer than the row coming from the
/// gateway. A listing can lag behind a chat just updated on this device;
/// overwriting the fresher cached row makes the sidebar jump backwards.
///
/// [pruneMissing] controls cached rows whose ids are absent from [incoming].
/// A complete listing prunes them (the chat was deleted or archived), while a
/// partial or fallback listing keeps them so a degraded gateway cannot empty
/// the sidebar.
List<Session> ngMergeIncomingSessions(
  List<Session> incoming,
  List<Session> local, {
  bool pruneMissing = true,
}) {
  if (local.isEmpty) return incoming;
  final byId = <String, Session>{for (final s in local) s.id: s};
  double recency(Session s) => s.lastActive > 0 ? s.lastActive : s.startedAt;
  final merged = <Session>[];
  final seenIds = <String>{};
  for (final row in incoming) {
    seenIds.add(row.id);
    final cached = byId[row.id];
    merged.add(cached != null && recency(cached) > recency(row) ? cached : row);
  }
  if (!pruneMissing) {
    var keptLocalOnly = false;
    for (final row in local) {
      if (!seenIds.add(row.id)) continue;
      merged.add(row);
      keptLocalOnly = true;
    }
    if (keptLocalOnly) {
      merged.sort((a, b) => recency(b).compareTo(recency(a)));
    }
  }
  return merged;
}

/// Holds the sidebar's session list so it survives the drawer closing.
class NgSessionsModel extends ChangeNotifier {
  NgSessionsModel(NgScope scope) : _scope = scope {
    _restoreCache();
    _listen();
  }

  /// Cold-start cache: the last list is shown before the first network page.
  /// It is keyed by connection, active profile and gateway so switching stores
  /// never mixes another server's chats in.
  static const _cacheVersion = 1;
  static const _cacheLimit = 120;

  static String _cacheKey(NgScope scope) =>
      'nextgen_sessions_cache.${scope.connection.id}.'
      '${scope.connection.gatewayProfile ?? ''}.'
      '${scope.gateway.url.display}';

  void _restoreCache() {
    try {
      final raw = _scope.prefs.getString(_cacheKey(_scope));
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final cachedProfiles = (decoded['profiles'] as List?)
          ?.whereType<String>()
          .where((p) => p.trim().isNotEmpty)
          .toList(growable: false);
      if (cachedProfiles != null && cachedProfiles.isNotEmpty) {
        profiles = List<String>.unmodifiable(cachedProfiles);
      }
      final rows = decoded['sessions'];
      if (rows is! List) return;
      sessions = [
        for (final row in rows)
          if (row is Map) Session.fromJson(row.cast<String, dynamic>()),
      ]..sort((a, b) => _recency(b).compareTo(_recency(a)));
      // Preserve whether the cached rows were merged across profiles: a
      // single-profile cache must keep falling back to the connection's own
      // profile for labels and per-chat API routing.
      _aggregated = decoded['aggregated'] == true;
    } catch (_) {
      // A corrupt cache is only a missing cache; the network refresh wins.
    }
  }

  void _saveCache() {
    if (query.isNotEmpty || _browse != _NgSessionBrowse.chats) return;
    try {
      final data = <String, dynamic>{
        'v': _cacheVersion,
        'aggregated': _aggregated,
        'profiles': profiles,
        'sessions': [
          for (final s
              in ([...sessions]
                    ..sort((a, b) => _recency(b).compareTo(_recency(a))))
                  .take(_cacheLimit))
            s.toJson(),
        ],
      };
      unawaited(_scope.prefs.setString(_cacheKey(_scope), jsonEncode(data)));
    } catch (_) {
      // Persisting is best effort; the network list is authoritative.
    }
  }

  NgScope _scope;
  NgScope get scope => _scope;

  NgArtifactsController? _artifactsIndex;

  /// Cross-chat artifact index, created on first use. It lives here rather than
  /// on the Artifacts page so a rebuild started there keeps running after the
  /// page is popped, and the next visit can join it or read its cache.
  NgArtifactsController get artifactsIndex =>
      _artifactsIndex ??= NgArtifactsController(
        cache: () => NgArtifactsCache(
          scope.prefs,
          NgArtifactsCache.keyFor(
            connectionId: scope.connection.id,
            profile: scope.gateway.profile,
            gateway: scope.gateway.url.display,
          ),
        ),
        sessionList: () => sessions,
        sessionRefresher: refresh,
        loadPage: (session, {required limit, required offset}) async {
          final client = apiFor(session);
          return ngDecodeHistory(
            await client.getMessagesBytes(
              session.id,
              limit: limit,
              offset: offset,
              profile: profileOf(session),
            ),
          );
        },
      );

  set scope(NgScope value) {
    if (identical(value.gateway, _scope.gateway) &&
        value.connection.id == _scope.connection.id) {
      _scope = value;
      return;
    }
    _generation++;
    _activeExpiry?.cancel();
    _scope = value;
    _seen = null;
    _showSubagents = null;
    sessions = [];
    profiles = const [];
    _aggregated = false;
    _profilesRetryAt = null;
    _serverOffset = 0;
    hasMore = false;
    // The in-flight index belongs to the old gateway; drop its progress and
    // restore whatever the new gateway cached.
    _artifactsIndex?.reset();
    // The in-flight page/refresh belongs to the old scope; its generation
    // guard will discard the result, so clear its spinners here.
    loading = false;
    loadingMore = false;
    _restoreCache();
    _listen();
  }

  List<Session> sessions = [];

  /// Profiles whose chats this list merges, from the gateway's authenticated
  /// `/api/profiles`. Empty until the list is known, which keeps single-profile
  /// and legacy gateways on the plain scoped listing.
  List<String> profiles = const [];

  /// Whether the last listing actually came from the all-profiles endpoint.
  /// The name list can survive a failed refresh, so this cannot be inferred
  /// from [profiles] alone.
  bool _aggregated = false;

  bool get aggregatesProfiles => _aggregated;

  /// The running state a chat controller already knows for [id], or null when
  /// this app has not loaded that chat. A finished turn clears the spinner
  /// immediately instead of waiting out the gateway's five-minute window.
  bool? Function(String id)? isKnownRunning;

  /// The profile that owns [s], preferring the row's own tag from the
  /// all-profiles endpoint and falling back to the connection's profile.
  String? profileOf(Session s) =>
      s.profile ??
      (aggregatesProfiles ? null : scope.connection.gatewayProfile);

  /// The small label shown under a chat title: the owning profile's alias.
  String profileLabelOf(Session s) => ngProfileDisplayName(
    scope,
    profileOf(s) ??
        (aggregatesProfiles ? null : scope.connection.gatewayProfile),
  );

  /// A REST client scoped to [s]'s profile, so pin/read/rename actions on a
  /// chat from another profile reach the store that owns it.
  DashboardApiClient apiFor(Session s) {
    final profile = profileOf(s);
    if (!aggregatesProfiles || profile == null) return scope.gateway.api;
    return DashboardApiClient.withDashboard(
      scope.gateway.dashboard,
      profile: profile,
    );
  }

  _NgSessionBrowse _browse = _NgSessionBrowse.chats;
  bool? _showSubagents;

  /// Search retains its existing source scope. Normal chat presentation and
  /// filling share one policy, including badges and attention summaries.
  bool includesChat(Session session) =>
      !isCronSession(session) &&
      !_isGroupChatSession(session) &&
      (query.isNotEmpty ||
          !isInternalListingSession(session, showSubagents: _showSubagents));

  /// Group chat plumbing belongs to the Bots tab, never Sessions.
  static bool _isGroupChatSession(Session session) =>
      session.source.toLowerCase().contains('group') ||
      session.title.trim().toLowerCase().startsWith('group:');

  /// Whether [s] belongs in the current browse scope. Chats use the normal
  /// presentation rules; Crons and Kanban are exact-source views of the
  /// unfiltered listing.
  bool _matchesBrowse(Session s, _NgSessionBrowse browse) => switch (browse) {
    _NgSessionBrowse.chats => includesChat(s),
    _NgSessionBrowse.crons => isCronSession(s),
    _NgSessionBrowse.kanban => isKanbanSession(s),
  };

  void browseMachine(NgSidebarFilter filter) {
    final next = switch (filter) {
      NgSidebarFilter.crons => _NgSessionBrowse.crons,
      NgSidebarFilter.kanban => _NgSessionBrowse.kanban,
      _ => _NgSessionBrowse.chats,
    };
    if (_browse == next) return;
    _browse = next;
    _generation++;
    unawaited(refresh());
  }

  /// The chat on screen: never unread while it's shown.
  String? currentId;

  NgSeenStore? _seen;
  NgSeenStore get seen =>
      _seen ??= NgSeenStore(scope.prefs, scope.connection.id);

  StreamSubscription<dynamic>? _changes;
  Timer? _changedDebounce;
  Timer? _activeExpiry;

  /// When true (app backgrounded), socket-driven refreshes are suppressed.
  bool paused = false;

  /// Whether the sidebar drawer is open: use a shorter debounce when visible.
  bool drawerOpen = false;

  /// Another client (or a background turn) moved the gateway's chats on:
  /// read the list again so new progress shows as unread. Throttled to avoid
  /// 1 Hz HTTP churn while multiple chats stream.
  void _listen() {
    _changes?.cancel();
    _changes = scope.gateway.events.listen((event) {
      if (event.type != 'sessions.changed' && event.type != 'session.title') {
        return;
      }
      if (paused) return;
      _changedDebounce?.cancel();
      final delay = drawerOpen
          ? const Duration(seconds: 2)
          : const Duration(seconds: 5);
      _changedDebounce = Timer(delay, refresh);
    });
  }

  /// The gateway's `is_active` is a five-minute liveness window, not a live
  /// turn flag. A chat this app has loaded asks its controller instead, so a
  /// finished turn clears the spinner at once; the window remains the fallback
  /// for chats never opened here.
  bool isRunning(Session s) {
    // A loaded controller is the source of truth even if the server row has
    // not caught up yet: a just-sent turn should spin at once, and a finished
    // one must stop even while its five-minute window is still open.
    final known = isKnownRunning?.call(s.id);
    if (known != null) return known;
    if (!s.isActive || s.endedAt != null) return false;
    final now = DateTime.now().millisecondsSinceEpoch / 1000.0;
    return now - s.lastActive < kSessionActiveWindowSeconds;
  }

  /// Wakes the drawer when a chat's own running state changes, without a
  /// server round trip.
  void poke() => notifyListeners();

  /// Rebuild the drawer when the soonest liveness window ends, so a spinner
  /// disappears on its own instead of waiting for another socket event.
  void _scheduleActiveExpiry() {
    _activeExpiry?.cancel();
    final now = DateTime.now().millisecondsSinceEpoch / 1000.0;
    var soonest = double.infinity;
    for (final s in sessions) {
      if (!isRunning(s)) continue;
      final left = kSessionActiveWindowSeconds - (now - s.lastActive);
      if (left > 0 && left < soonest) soonest = left;
    }
    if (!soonest.isFinite) return;
    _activeExpiry = Timer(Duration(seconds: soonest.ceil() + 1), () {
      notifyListeners();
      _scheduleActiveExpiry();
    });
  }

  /// Whether [s] has progress the user hasn't seen (Kyllene's unread mark).
  bool isUnread(Session s) => s.id != currentId && seen.chats.isUnread(s);

  /// The highlight [s] gets in the list.
  NgChatAttention attentionOf(Session s, {Set<String>? needsYou}) {
    if ((needsYou ?? scope.gateway.needsYou).contains(s.id)) {
      return NgChatAttention.waiting;
    }
    if (!isUnread(s)) return NgChatAttention.none;
    return isRunning(s) ? NgChatAttention.updates : NgChatAttention.finished;
  }

  /// Chats besides the one on screen with something to see, for the badge.
  int get unreadCount => sessions
      .where(
        (s) =>
            includesChat(s) &&
            s.id != currentId &&
            attentionOf(s) != NgChatAttention.none,
      )
      .length;

  /// The most urgent highlight among chats besides the one on screen.
  NgChatAttention get topAttention {
    final needsYou = scope.gateway.needsYou;
    var top = NgChatAttention.none;
    for (final s in sessions) {
      if (!includesChat(s) || s.id == currentId) continue;
      final a = attentionOf(s, needsYou: needsYou);
      if (a.index < top.index) top = a;
    }
    return top;
  }

  /// Records the user saw [id] up to now (or its newest activity), clearing
  /// the gateway's shared unread mark too when it keeps one.
  void markRead(String? id, {bool running = false}) {
    if (id == null || id.isEmpty) return;
    final i = sessions.indexWhere((s) => s.id == id);
    final row = i >= 0 ? sessions[i] : null;
    final now = DateTime.now().millisecondsSinceEpoch / 1000.0;
    final activity = row == null
        ? 0.0
        : (row.lastActive > 0 ? row.lastActive : row.startedAt);
    seen.markLooked(id, activity > now ? activity : now, running: running);
    if (row != null && (row.unread || row.lastReadAt != null)) {
      sessions[i] = row.withReadState(unread: false, lastReadAt: now);
      if (row.unread || (row.lastReadAt ?? 0) < activity) {
        unawaited(
          apiFor(row).setSessionUnread(id, unread: false).catchError((_) {}),
        );
      }
    }
    notifyListeners();
  }

  /// Marks [s] unread here and, when the gateway keeps read state, for every
  /// client.
  void markUnread(Session s) {
    seen.markUnread(s.id);
    final i = sessions.indexWhere((e) => e.id == s.id);
    if (i >= 0 && s.lastReadAt != null) {
      sessions[i] = s.withReadState(unread: true, lastReadAt: 0);
      unawaited(
        apiFor(s).setSessionUnread(s.id, unread: true).catchError((_) {}),
      );
    }
    notifyListeners();
  }

  bool loading = false;

  /// True only while [loadMore] appends a page. Refreshes set [loading], but
  /// the drawer's bottom spinner must not appear for those: a periodic refresh
  /// with nothing left to page looked like a never-ending load.
  bool loadingMore = false;
  bool hasMore = false;

  /// One server page. Browse reads several when cron or internal runs fill
  /// an older server's first pages with rows the chat list hides.
  static const int _pageSize = 60;

  /// Stop filling once the chat list has this many rows to show.
  static const int _targetChats = 20;

  /// Hard bound on one refresh so a cron-heavy store cannot turn it into an
  /// unbounded scan; Load more continues past it.
  static const int _maxRefreshPages = 10;

  /// Raw rows consumed from the current server scope. Shell suppression and
  /// visible-source filtering must never be used as a server offset.
  int _serverOffset = 0;

  /// Whether the last listing covered every profile store. Partial and
  /// fallback listings must not prune cached rows or replace the cache.
  bool _listingComplete = true;

  String? error;
  String query = '';
  Timer? _debounce;
  int _generation = 0;
  Future<void>? _refreshing;
  bool _refreshPending = false;

  /// A gateway that cannot list profiles must not be probed on every refresh.
  DateTime? _profilesRetryAt;

  /// Coalesces bursts from lifecycle, drawer and socket events into one active
  /// request and at most one trailing request with the latest query.
  Future<void> refresh() {
    _refreshPending = true;
    return _refreshing ??= _drainRefreshes();
  }

  Future<void> _drainRefreshes() async {
    try {
      while (_refreshPending) {
        _refreshPending = false;
        await _refreshOnce();
      }
    } finally {
      _refreshing = null;
    }
  }

  Future<void> _refreshOnce() async {
    final generation = ++_generation;
    final api = scope.gateway.api;
    final browse = _browse;
    loading = true;
    error = null;
    _listingComplete = true;
    notifyListeners();
    try {
      // Warm-up is best effort and can lose a race with the first refresh, so
      // discover the profile list here too instead of staying single-profile
      // until the next launch. A gateway that does not support it is only
      // asked again after a short backoff.
      var aggregate = cachedNgProfiles(scope);
      if (aggregate == null || aggregate.isEmpty) {
        final now = DateTime.now();
        final retryAt = _profilesRetryAt;
        // Only probe a live gateway: an unstarted one (as in model tests) has
        // no HTTP session, and a disconnected one will refresh on reconnect.
        if (scope.gateway.state.isConnected &&
            (retryAt == null || !now.isBefore(retryAt))) {
          try {
            aggregate = await ngProfiles(scope);
            _profilesRetryAt = null;
          } catch (_) {
            // Offline or unsupported: retry after the backoff.
            _profilesRetryAt = now.add(const Duration(seconds: 15));
          }
          if (generation != _generation) return;
        }
      }
      if (aggregate != null && aggregate.isNotEmpty) {
        profiles = List<String>.unmodifiable(aggregate);
      }
      if (profiles.isNotEmpty) {
        try {
          await _refreshAcrossProfiles(generation, browse);
        } catch (_) {
          if (generation != _generation) return;
          // A gateway that lists profiles but predates the merged endpoint
          // still has every profile's own listing. Fan out so the other
          // profiles' chats do not vanish, and only fall back to the single
          // scoped listing if even that fails.
          try {
            await _refreshFanOut(generation, browse);
          } catch (_) {
            if (generation != _generation) return;
            await _refreshSingleProfile(
              api,
              generation,
              browse,
              complete: false,
            );
          }
        }
      } else {
        await _refreshSingleProfile(api, generation, browse);
      }
      if (generation != _generation) return;
      // The chat on screen is read through whatever the list now says.
      final current = currentId;
      if (current != null) {
        final row = sessions.where((s) => s.id == current).firstOrNull;
        if (row != null && seen.chats.isUnread(row)) {
          markRead(current);
        }
      }
    } catch (e) {
      if (generation != _generation) return;
      error = '$e'.replaceFirst('Exception: ', '');
    } finally {
      if (generation == _generation) {
        loading = false;
        // A refresh supersedes an in-flight append; its own finally will not
        // run for this generation, so clear the bottom spinner here.
        loadingMore = false;
        if (error == null && _listingComplete) _saveCache();
        notifyListeners();
        _scheduleActiveExpiry();
      }
    }
  }

  static double _recency(Session s) =>
      s.lastActive > 0 ? s.lastActive : s.startedAt;

  /// One page of every profile, merged by recency. The gateway's
  /// `/api/profiles/sessions` fan-out does the merge and tags each row with
  /// its owning profile; search still runs per profile because that endpoint
  /// has no title filter.
  Future<void> _refreshAcrossProfiles(
    int generation,
    _NgSessionBrowse browse,
  ) async {
    final api = scope.gateway.api;
    final names = profiles;
    if (query.isNotEmpty) {
      final pages = await Future.wait(
        names.map((profile) async {
          final page = await api.getProfileSessionsPage(
            profile: profile,
            limit: _pageSize,
            title: query,
          );
          return (profile: profile, sessions: page.sessions);
        }),
      );
      if (generation != _generation) return;
      final seenIds = <String>{};
      final collected = <Session>[
        for (final page in pages)
          for (final session in page.sessions)
            if (!session.isUntitledCronShell && seenIds.add(session.id))
              session.profile == null
                  ? session.withProfile(page.profile)
                  : session,
      ];
      sessions = ngMergeIncomingSessions(collected, sessions);
      _aggregated = true;
      _serverOffset = 0;
      hasMore = false;
      return;
    }
    // A profile-local read preserves the gateway's Show subagents choice
    // even on servers that ignore exclude_sources. Never write config.
    if (browse == _NgSessionBrowse.chats) {
      final showSubagents = await api.showSubagentSessions();
      if (generation != _generation) return;
      _showSubagents = showSubagents;
    }
    final page = await api.getAllProfilesSessionsPage(
      limit: _pageSize,
      excludeSources: browse == _NgSessionBrowse.chats
          ? kChatListingExcludedSources
          : null,
    );
    if (generation != _generation) return;
    _listingComplete = page.complete;
    sessions = ngMergeIncomingSessions(
      page.sessions.where((s) => !s.isUntitledCronShell).toList(),
      sessions,
      pruneMissing: page.complete,
    );
    _aggregated = true;
    _serverOffset = page.sessions.length;
    // A partial page omits whole profiles, so its window cannot be paged.
    hasMore = page.complete && page.hasMore;
  }

  /// Older gateways have no merged `/api/profiles/sessions` endpoint. Reading
  /// each profile's own first page keeps every profile's chats visible instead
  /// of silently showing only the connection's default profile.
  Future<void> _refreshFanOut(int generation, _NgSessionBrowse browse) async {
    final api = scope.gateway.api;
    final names = profiles;
    if (browse == _NgSessionBrowse.chats) {
      final showSubagents = await api.showSubagentSessions();
      if (generation != _generation) return;
      _showSubagents = showSubagents;
    }
    final pages = await Future.wait(
      names.map((profile) async {
        try {
          final page = await api.getProfileSessionsPage(
            profile: profile,
            limit: _pageSize,
            excludeSources: browse == _NgSessionBrowse.chats
                ? kChatListingExcludedSources
                : null,
          );
          return (profile: profile, sessions: page.sessions, ok: true);
        } catch (_) {
          // One profile being unavailable must not hide the others.
          return (profile: profile, sessions: const <Session>[], ok: false);
        }
      }),
    );
    if (generation != _generation) return;
    if (!pages.any((page) => page.ok)) {
      throw StateError('No profile listing was readable');
    }
    final seenIds = <String>{};
    // Fan-out reads only the first page of each profile, so a missing row may
    // simply be older than the page limit. Never treat it as a deletion. A
    // successful fan-out still covers every profile store, so its merged view
    // is safe to cache.
    _listingComplete = pages.every((page) => page.ok);
    sessions = ngMergeIncomingSessions(
      [
        for (final page in pages)
          for (final session in page.sessions)
            if (!session.isUntitledCronShell && seenIds.add(session.id))
              session.profile == null
                  ? session.withProfile(page.profile)
                  : session,
      ]..sort((a, b) => _recency(b).compareTo(_recency(a))),
      sessions,
      pruneMissing: false,
    );
    _aggregated = true;
    _serverOffset = 0;
    hasMore = false;
  }

  Future<void> _refreshSingleProfile(
    DashboardApiClient api,
    int generation,
    _NgSessionBrowse browse, {
    bool complete = true,
  }) async {
    _aggregated = false;
    _listingComplete = complete;
    if (query.isNotEmpty) {
      // Search is one server-side read; it does not page.
      final page = await api.getSessionsPage(limit: _pageSize, title: query);
      if (generation != _generation) return;
      sessions = ngMergeIncomingSessions(
        page.sessions.where((s) => !s.isUntitledCronShell).toList(),
        sessions,
      );
      _serverOffset = 0;
      hasMore = false;
      return;
    }
    // A profile-local read preserves the gateway's Show subagents choice
    // even on servers that ignore exclude_sources. Never write config.
    if (browse == _NgSessionBrowse.chats) {
      final showSubagents = await api.showSubagentSessions();
      if (generation != _generation) return;
      _showSubagents = showSubagents;
    }
    // Older gateways may ignore exclusions. Count only visible rows, but
    // advance through raw windows so machine-heavy pages cannot starve
    // real chats (#297, #362). Crons and Kanban retain the unfiltered
    // transport.
    final collected = <Session>[];
    final seenIds = <String>{};
    var offset = 0;
    var pages = 0;
    var more = false;
    while (pages < _maxRefreshPages) {
      final page = await api.getSessionsPage(
        limit: _pageSize,
        offset: offset,
        excludeSources: browse == _NgSessionBrowse.chats
            ? kChatListingExcludedSources
            : null,
      );
      if (generation != _generation) return;
      pages++;
      offset += page.sessions.length;
      for (final s in page.sessions) {
        if (s.isUntitledCronShell || !seenIds.add(s.id)) continue;
        collected.add(s);
      }
      more = page.hasMore;
      if (!more || page.sessions.isEmpty) break;
      final visible = collected.where((s) => _matchesBrowse(s, browse)).length;
      if (visible >= _targetChats) break;
    }
    if (generation != _generation) return;
    sessions = ngMergeIncomingSessions(
      collected,
      sessions,
      pruneMissing: complete,
    );
    _serverOffset = offset;
    hasMore = more;
  }

  Future<void> loadMore() async {
    if (loading || !hasMore || query.isNotEmpty) return;
    final generation = _generation;
    loading = true;
    loadingMore = true;
    notifyListeners();
    try {
      final api = scope.gateway.api;
      final browse = _browse;
      if (aggregatesProfiles) {
        final page = await api.getAllProfilesSessionsPage(
          limit: _pageSize,
          offset: _serverOffset,
          excludeSources: browse == _NgSessionBrowse.chats
              ? kChatListingExcludedSources
              : null,
        );
        if (generation != _generation) return;
        _listingComplete = _listingComplete && page.complete;
        _serverOffset += page.sessions.length;
        final known = sessions.map((s) => s.id).toSet();
        sessions = [
          ...sessions,
          for (final session in page.sessions)
            if (!session.isUntitledCronShell && known.add(session.id)) session,
        ];
        // Partial pages cover only the readable profiles, so the shared
        // offset no longer aligns with the gateway's full window.
        hasMore = page.complete && page.sessions.isNotEmpty && page.hasMore;
        return;
      }
      final collected = [...sessions];
      final known = collected.map((s) => s.id).toSet();
      var addedVisible = 0;
      for (var pages = 0; pages < _maxRefreshPages; pages++) {
        final page = await api.getSessionsPage(
          limit: _pageSize,
          offset: _serverOffset,
          excludeSources: browse == _NgSessionBrowse.chats
              ? kChatListingExcludedSources
              : null,
        );
        if (generation != _generation) return;
        _serverOffset += page.sessions.length;
        for (final session in page.sessions) {
          if (session.isUntitledCronShell || !known.add(session.id)) continue;
          collected.add(session);
          if (_matchesBrowse(session, browse)) {
            addedVisible++;
          }
        }
        sessions = [...collected];
        hasMore = page.sessions.isNotEmpty && page.hasMore;
        if (!hasMore || addedVisible >= _targetChats) break;
      }
    } catch (_) {
      if (generation != _generation) return;
      hasMore = false;
    } finally {
      if (generation == _generation) {
        loading = false;
        loadingMore = false;
        if (_listingComplete) _saveCache();
        notifyListeners();
        _scheduleActiveExpiry();
      }
    }
  }

  void search(String value) {
    query = value.trim();
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), refresh);
  }

  void clearSearch() {
    _debounce?.cancel();
    query = '';
    unawaited(refresh());
  }

  void replace(Session updated) {
    final i = sessions.indexWhere((s) => s.id == updated.id);
    if (i >= 0) {
      sessions[i] = updated;
      notifyListeners();
    }
  }

  void remove(String id) {
    sessions.removeWhere((s) => s.id == id);
    notifyListeners();
  }

  @override
  void dispose() {
    _generation++;
    _refreshPending = false;
    _debounce?.cancel();
    _changedDebounce?.cancel();
    _activeExpiry?.cancel();
    _changes?.cancel();
    _artifactsIndex?.dispose();
    super.dispose();
  }
}

String ngSessionTitle(Session s) {
  if (s.title.trim().isNotEmpty) return s.title.trim();
  if (s.preview.trim().isNotEmpty) return s.preview.trim();
  return ngL.ng_new_chat;
}

DateTime? ngSessionTime(Session s) {
  final t = s.lastActive > 0 ? s.lastActive : s.startedAt;
  if (t <= 0) return null;
  return DateTime.fromMillisecondsSinceEpoch((t * 1000).round());
}

/// One of a chat row's actions: the value [_NgSessionsSidebarState] runs,
/// and how both the long-press sheet and the desktop menu show it.
typedef _NgChatAction = ({
  String value,
  IconData icon,
  String label,
  bool danger,
});

/// Desktop platforms, where a mouse is the main pointer: the open chat's row
/// keeps its ⋯ button in view there.
bool get _desktopPointer => switch (defaultTargetPlatform) {
  TargetPlatform.windows ||
  TargetPlatform.macOS ||
  TargetPlatform.linux => true,
  TargetPlatform.android ||
  TargetPlatform.iOS ||
  TargetPlatform.fuchsia => false,
};

class NgSessionsSidebar extends StatefulWidget {
  const NgSessionsSidebar({
    super.key,
    required this.model,
    required this.currentSessionId,
    required this.onOpen,
    required this.onNewChat,
    required this.onDestination,
    this.onNewGroupChat,
    this.onOpenDestinations,
    this.onCollapse,
    this.bots,
    this.onOpenBot,
    this.onOpenGroup,
    this.selectedTab,
    this.onTabChanged,
    this.embedded = false,
  });

  /// Shown permanently in a wide window's shell rather than inside a [Drawer].
  final bool embedded;

  final NgSessionsModel model;
  final String? currentSessionId;
  final ValueChanged<Session> onOpen;

  /// Starts a new chat on [profile]'s store; null means the connection's own.
  final void Function(String? profile) onNewChat;
  final ValueChanged<NgDestination> onDestination;

  /// Opens the right sidebar from the header, so it is reachable from the
  /// Bots tab too (not only by an edge swipe).
  final VoidCallback? onOpenDestinations;

  /// Collapses the permanent desktop sidebar into a narrow rail.
  final VoidCallback? onCollapse;

  /// Offered beside New chat while the Bots tab is showing.
  final Future<void> Function()? onNewGroupChat;
  final NgBotsModel? bots;
  final ValueChanged<NgBot>? onOpenBot;
  final ValueChanged<NgGroupChat>? onOpenGroup;

  /// The tab the sidebar shows. When supplied, the owner keeps it across
  /// drawer rebuilds; otherwise the sidebar keeps it locally.
  final NgSidebarTab? selectedTab;

  /// Fired when the user switches tabs, so the owner can persist it.
  final ValueChanged<NgSidebarTab>? onTabChanged;

  @override
  State<NgSessionsSidebar> createState() => _NgSessionsSidebarState();
}

class _NgSessionsSidebarState extends State<NgSessionsSidebar> {
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _scroll = ScrollController();
  NgSidebarFilter _filter = NgSidebarFilter.all;
  NgSidebarTab _tab = NgSidebarTab.sessions;
  NgBotsModel? _bots;

  /// The search field starts as a small circular button and expands when the
  /// user taps it, leaving room for the tabs and destinations button.
  bool _searchExpanded = false;

  /// Rows rendered before Load more. The drawer opens with the newest
  /// [NextGenPreferences.defaultSidebarRows]; Settings can raise or lower it.
  int _visible = NextGenPreferences.defaultSidebarRows;
  int _rowCap = NextGenPreferences.defaultSidebarRows;
  bool _rowsLoaded = false;

  @override
  void initState() {
    super.initState();
    NextGenPreferences.sidebarRowsNotifier.addListener(_onRowCapChanged);
    _tab = widget.selectedTab ?? NgSidebarTab.sessions;
    _search.text = widget.model.query;
    // The model and its server cursor outlive the drawer. Reopening it must
    // not show All while still paging a machine-run authority.
    _filter = switch (widget.model._browse) {
      _NgSessionBrowse.crons => NgSidebarFilter.crons,
      _NgSessionBrowse.kanban => NgSidebarFilter.kanban,
      _NgSessionBrowse.chats => NgSidebarFilter.all,
    };
    _scroll.addListener(() {
      if (_scroll.position.extentAfter < 400) widget.model.loadMore();
    });
    _searchFocus.addListener(_onSearchFocus);
  }

  void _onSearchFocus() {
    if (!mounted) return;
    if (_searchFocus.hasFocus) {
      if (!_searchExpanded) setState(() => _searchExpanded = true);
      return;
    }
    // A field with text stays open so the user can see and edit it; an empty
    // one folds back into the circle.
    if (_searchExpanded && _search.text.isEmpty && mounted) {
      setState(() => _searchExpanded = false);
    }
  }

  /// Picks a profile (when the gateway has more than one) and starts a chat
  /// there. The old top-of-sidebar profile switch lives here now.
  Future<void> _startChat() async {
    // The picker marks the open chat's profile as current, not always the
    // server default.
    Session? open;
    for (final s in widget.model.sessions) {
      if (s.id == widget.currentSessionId) {
        open = s;
        break;
      }
    }
    final choice = await showNgNewChatProfilePicker(
      context,
      currentProfile: open == null ? null : widget.model.profileOf(open),
    );
    if (!mounted || choice == null) return;
    widget.onNewChat(choice.profile);
  }

  Future<void> _newChatPressed() async {
    final createGroup = widget.onNewGroupChat;
    if (_tab != NgSidebarTab.bots || createGroup == null) {
      await _startChat();
      return;
    }
    final choice = await showNgSheet<String>(
      context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              key: const Key('ng-new-chat-option'),
              leading: const Icon(Icons.edit_square),
              title: Text(ngL.ng_new_chat),
              onTap: () => Navigator.of(ctx).pop('chat'),
            ),
            ListTile(
              key: const Key('ng-new-group-option'),
              leading: const Icon(Icons.group_add_outlined),
              title: Text(ngL.ng_new_group_chat),
              onTap: () => Navigator.of(ctx).pop('group'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'group') {
      await createGroup();
    } else {
      await _startChat();
    }
  }

  @override
  void didUpdateWidget(covariant NgSessionsSidebar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final selected = widget.selectedTab;
    if (selected != null) _tab = selected;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bots ??= widget.bots ?? NgBotsModel(NgScope.of(context));
    if (!_rowsLoaded) {
      _rowsLoaded = true;
      _rowCap = NextGenPreferences.sidebarRows(NgScope.of(context).prefs);
      _visible = _rowCap;
      NextGenPreferences.sidebarRowsNotifier.value = _rowCap;
    }
  }

  void _onRowCapChanged() {
    final cap = NextGenPreferences.sidebarRowsNotifier.value;
    if (!mounted || cap == _rowCap) return;
    setState(() {
      _rowCap = cap;
      _visible = cap;
    });
  }

  @override
  void dispose() {
    NextGenPreferences.sidebarRowsNotifier.removeListener(_onRowCapChanged);
    _search.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    if (widget.bots == null) _bots?.dispose();
    super.dispose();
  }

  /// The actions offered for [s], in order. The long-press sheet and the
  /// mouse/keyboard menu both show exactly these.
  List<_NgChatAction> _actionItems(Session s) {
    final unread = widget.model.isUnread(s);
    return [
      if (s.pinKnown)
        (
          value: 'pin',
          icon: s.pinned ? Icons.push_pin_outlined : Icons.push_pin,
          label: s.pinned ? ngL.ng_unpin : ngL.ng_pin,
          danger: false,
        ),
      if (s.id != widget.currentSessionId)
        (
          value: 'read',
          icon: unread
              ? Icons.mark_chat_read_outlined
              : Icons.mark_chat_unread_outlined,
          label: unread ? ngL.ng_mark_as_read : ngL.ng_mark_as_unread,
          danger: false,
        ),
      (
        value: 'rename',
        icon: Icons.edit_outlined,
        label: ngL.ng_rename,
        danger: false,
      ),
      (
        value: 'archive',
        icon: Icons.archive_outlined,
        label: ngL.ng_archive,
        danger: false,
      ),
      (
        value: 'delete',
        icon: Icons.delete_outline,
        label: ngL.ng_delete,
        danger: true,
      ),
    ];
  }

  /// Opens [s]'s actions: a menu at the global point [at] for a mouse or
  /// keyboard, otherwise (long-press) the bottom sheet.
  Future<void> _actions(Session s, {Offset? at}) async {
    final api = widget.model.apiFor(s);
    final choice = at == null
        ? await _actionSheet(s)
        : await _actionMenu(s, at);
    if (!mounted || choice == null) return;
    await _runAction(s, choice, api);
  }

  Future<String?> _actionSheet(Session s) {
    final c = NgColors.of(context);
    return showNgSheet<String>(
      context,
      desktopDialog: false,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
              child: Text(
                ngSessionTitle(s),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: NgType.heading.copyWith(color: c.text),
              ),
            ),
            for (final a in _actionItems(s))
              ListTile(
                leading: Icon(a.icon, color: a.danger ? c.danger : null),
                title: Text(
                  a.label,
                  style: a.danger ? TextStyle(color: c.danger) : null,
                ),
                onTap: () => Navigator.pop(context, a.value),
              ),
          ],
        ),
      ),
    );
  }

  /// The desktop presentation: a compact menu anchored at [at].
  Future<String?> _actionMenu(Session s, Offset at) {
    final c = NgColors.of(context);
    final overlay =
        Navigator.of(context).overlay!.context.findRenderObject()! as RenderBox;
    return showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        overlay.globalToLocal(at) & Size.zero,
        Offset.zero & overlay.size,
      ),
      color: c.sheet,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(NgRadii.md),
        side: BorderSide(color: c.stroke),
      ),
      items: [
        for (final a in _actionItems(s))
          PopupMenuItem<String>(
            value: a.value,
            height: 40,
            child: Row(
              children: [
                Icon(a.icon, size: 18, color: a.danger ? c.danger : c.text3),
                const SizedBox(width: 12),
                Flexible(
                  child: Text(
                    a.label,
                    style: NgType.bodySmall.copyWith(
                      color: a.danger ? c.danger : c.text,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Future<void> _runAction(
    Session s,
    String choice,
    DashboardApiClient api,
  ) async {
    try {
      switch (choice) {
        case 'read':
          if (widget.model.isUnread(s)) {
            widget.model.markRead(s.id);
          } else {
            widget.model.markUnread(s);
          }
        case 'pin':
          await api.setSessionPinned(sessionId: s.id, pinned: !s.pinned);
          await widget.model.refresh();
        case 'rename':
          final title = await ngPromptText(
            context,
            title: ngL.ng_rename_chat,
            initial: ngSessionTitle(s),
          );
          if (title == null || title.trim().isEmpty) return;
          await api.renameSession(sessionId: s.id, title: title);
          await widget.model.refresh();
        case 'archive':
          await api.setSessionArchived(
            sessionId: s.id,
            archived: true,
            clearPin: true,
          );
          widget.model.remove(s.id);
          if (mounted) ngToast(context, ngL.ng_archived);
        case 'delete':
          final ok = await ngConfirm(
            context,
            title: ngL.ng_delete_this_chat,
            body: ngL.ng_it_is_removed_from_the_gateway,
          );
          if (!ok) return;
          await api.deleteSession(s.id);
          widget.model.remove(s.id);
      }
    } catch (e) {
      if (mounted) ngToast(context, '$e'.replaceFirst('Exception: ', ''));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final content = _content(c);
    if (widget.embedded) return SizedBox(width: 330, child: content);
    return Drawer(
      backgroundColor: Colors.transparent,
      width: 330,
      shape: const RoundedRectangleBorder(),
      child: content,
    );
  }

  Widget _content(NgColors c) {
    final scope = NgScope.of(context);
    return NgGlassSurface(
      color: c.sidebar,
      child: NgGlow(
        child: SafeArea(
          child: ListenableBuilder(
            listenable: Listenable.merge([widget.model, _bots!, scope.gateway]),
            builder: (context, _) {
              final needsYou = scope.gateway.needsYou;
              final all = widget.model.sessions;
              final chats = all.where(widget.model.includesChat).toList();
              final filtered = switch (_filter) {
                NgSidebarFilter.all => chats,
                NgSidebarFilter.running =>
                  chats.where((s) => widget.model.isRunning(s)).toList(),
                NgSidebarFilter.needsYou =>
                  chats
                      .where(
                        (s) =>
                            needsYou.contains(s.id) || widget.model.isUnread(s),
                      )
                      .toList(),
                NgSidebarFilter.crons =>
                  all.where((s) => isCronSession(s)).toList(),
                NgSidebarFilter.kanban =>
                  all.where((s) => isKanbanSession(s)).toList(),
              };
              final visible = filtered.take(_visible).toList();
              final pinned =
                  _filter == NgSidebarFilter.all && widget.model.query.isEmpty
                  ? visible.where((s) => s.pinned).toList()
                  : <Session>[];
              final rest = visible.where((s) => !pinned.contains(s)).toList();
              final hasLocalMore = filtered.length > _visible;
              return Column(
                children: [
                  Padding(
                    // The compact search is 3px shorter than the full-width
                    // field it replaced; the extra bottom space keeps the chat
                    // list at exactly the same offset.
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 9),
                    child: Row(
                      children: [
                        _searchField(c),
                        const SizedBox(width: 8),
                        _tabToggle(c),
                        if (widget.onOpenDestinations != null) ...[
                          const SizedBox(width: 2),
                          IconButton(
                            key: const Key('ng-destinations-button-sidebar'),
                            tooltip: ngL.ng_destinations,
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.more_horiz, size: 20),
                            onPressed: widget.onOpenDestinations,
                          ),
                        ],
                        if (widget.onCollapse != null) ...[
                          const SizedBox(width: 2),
                          IconButton(
                            key: const Key('ng-collapse-sidebar-button'),
                            tooltip: 'Collapse sidebar',
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(
                              Icons.keyboard_double_arrow_left,
                              size: 20,
                            ),
                            onPressed: widget.onCollapse,
                          ),
                        ],
                      ],
                    ),
                  ),
                  Expanded(
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: _tab == NgSidebarTab.bots
                              ? NgBotsPane(
                                  model: _bots!,
                                  onOpenBot: widget.onOpenBot ?? (_) {},
                                  onOpenGroup: widget.onOpenGroup ?? (_) {},
                                )
                              : RefreshIndicator(
                                  onRefresh: widget.model.refresh,
                                  child: ListView(
                                    controller: _scroll,
                                    padding: const EdgeInsets.fromLTRB(
                                      10,
                                      4,
                                      10,
                                      96,
                                    ),
                                    children: [
                                      const SizedBox(height: 8),
                                      _filters(
                                        c,
                                        chats
                                            .where(
                                              (s) =>
                                                  needsYou.contains(s.id) ||
                                                  widget.model.isUnread(s),
                                            )
                                            .length,
                                      ),
                                      if (pinned.isNotEmpty) ...[
                                        NgSectionLabel(ngL.ng_pinned),
                                        for (final s in pinned)
                                          _tile(c, s, needsYou),
                                      ],
                                      if (pinned.isNotEmpty && rest.isNotEmpty)
                                        NgSectionLabel(ngL.ng_recent),
                                      if (widget.model.loading && all.isEmpty)
                                        const NgSkeletonList(rows: 7)
                                      else if (widget.model.error != null &&
                                          all.isEmpty)
                                        Padding(
                                          padding: const EdgeInsets.all(16),
                                          child: Text(
                                            widget.model.error!,
                                            style: NgType.bodySmall.copyWith(
                                              color: c.danger,
                                            ),
                                          ),
                                        )
                                      else if (!widget.model.loading &&
                                          filtered.isEmpty)
                                        Padding(
                                          padding: const EdgeInsets.all(24),
                                          child: Text(
                                            switch (_filter) {
                                              _
                                                  when widget
                                                      .model
                                                      .query
                                                      .isNotEmpty =>
                                                ngL.ng_no_chats_match,
                                              NgSidebarFilter.all =>
                                                ngL.ng_no_chats_yet,
                                              NgSidebarFilter.running =>
                                                ngL.ng_nothing_is_running,
                                              NgSidebarFilter.needsYou =>
                                                ngL.ng_nothing_is_waiting_on_you,
                                              NgSidebarFilter.crons =>
                                                AppLocalizations.of(
                                                      context,
                                                    )?.cron_conversations_empty ??
                                                    'Conversations from scheduled jobs appear here, including older runs.',
                                              NgSidebarFilter.kanban =>
                                                ngL.ng_kanban_sessions_empty,
                                            },
                                            textAlign: TextAlign.center,
                                            style: NgType.bodySmall.copyWith(
                                              color: c.text3,
                                            ),
                                          ),
                                        ),
                                      for (final s in rest)
                                        _tile(c, s, needsYou),
                                      // A short list has no scroll extent, so
                                      // scroll-only paging cannot grow it; offer
                                      // an explicit read on. Ten rows show first;
                                      // each tap reveals ten more, and only then
                                      // asks the gateway for another page.
                                      if ((hasLocalMore ||
                                              widget.model.hasMore) &&
                                          !widget.model.loadingMore &&
                                          widget.model.query.isEmpty)
                                        Padding(
                                          padding: const EdgeInsets.symmetric(
                                            vertical: 6,
                                          ),
                                          child: Center(
                                            child: TextButton.icon(
                                              key: const Key(
                                                'ng-sessions-load-more',
                                              ),
                                              onPressed: () {
                                                setState(
                                                  () => _visible += _rowCap,
                                                );
                                                if (!hasLocalMore &&
                                                    widget.model.hasMore) {
                                                  unawaited(
                                                    widget.model.loadMore(),
                                                  );
                                                }
                                              },
                                              icon: const Icon(
                                                Icons.expand_more,
                                                size: 18,
                                              ),
                                              label: Text(
                                                AppLocalizations.of(
                                                      context,
                                                    )?.load_more ??
                                                    'Load more…',
                                              ),
                                            ),
                                          ),
                                        ),
                                      if (widget.model.loadingMore)
                                        const Padding(
                                          padding: EdgeInsets.all(16),
                                          child: Center(
                                            child: SizedBox(
                                              width: 20,
                                              height: 20,
                                              child: NgSpinner(strokeWidth: 2),
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                        ),
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 12,
                          child: Align(
                            // Centred like Android's bottom navigation pill.
                            alignment: Alignment.bottomCenter,
                            child: Transform.scale(
                              scale: 0.8,
                              child: _newChatPill(c),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  _backendStatus(c, scope),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _searchField(NgColors c) {
    final expanded =
        _searchExpanded || _search.text.isNotEmpty || _searchFocus.hasFocus;
    final field = TextField(
      key: const Key('ng-session-search'),
      controller: _search,
      focusNode: _searchFocus,
      onTap: () {
        if (!_searchExpanded) setState(() => _searchExpanded = true);
      },
      onChanged: (value) {
        if (_tab == NgSidebarTab.bots) {
          _bots!.query = value;
        } else {
          widget.model.search(value);
        }
        setState(() => _visible = _rowCap);
      },
      style: NgType.body.copyWith(color: c.text),
      decoration: InputDecoration(
        isDense: true,
        filled: true,
        fillColor: c.input,
        contentPadding: expanded ? null : EdgeInsets.zero,
        prefixIcon: Icon(Icons.search, color: c.text3, size: 20),
        // Keep the collapsed circle the same height as the expanded field so
        // the header does not move the chat list when it opens.
        prefixIconConstraints: const BoxConstraints(
          minWidth: 48,
          minHeight: 48,
        ),
        suffixIcon: expanded && _search.text.isNotEmpty
            ? IconButton(
                key: const Key('ng-clear-search'),
                tooltip:
                    AppLocalizations.of(context)?.clear_search ??
                    'Clear search',
                icon: const Icon(Icons.clear, size: 18),
                color: c.text3,
                constraints: const BoxConstraints.tightFor(
                  width: 40,
                  height: 40,
                ),
                onPressed: () {
                  _search.clear();
                  if (_tab == NgSidebarTab.bots) {
                    _bots!.query = '';
                  } else {
                    widget.model.clearSearch();
                  }
                  _searchFocus.requestFocus();
                  setState(() => _visible = _rowCap);
                },
              )
            : null,
        hintText: expanded
            ? (_tab == NgSidebarTab.bots
                  ? ngL.ng_search_bots
                  : ngL.ng_search_chats)
            : null,
        hintStyle: NgType.body.copyWith(color: c.textMuted),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(NgRadii.full),
          borderSide: BorderSide.none,
        ),
      ),
    );
    // Keep the same widget structure in both states so the field keeps its
    // element (and text-input connection) when focus expands it. The flexible
    // slot always fills the row, keeping the tab and destination buttons on
    // the right while the collapsed field shows only its circle on the left.
    return Flexible(
      fit: FlexFit.tight,
      child: Align(
        alignment: Alignment.centerLeft,
        child: SizedBox(
          width: expanded ? double.infinity : 48,
          height: 48,
          child: field,
        ),
      ),
    );
  }

  Widget _tabToggle(NgColors c) {
    Widget tab(NgSidebarTab value, String label) {
      final selected = _tab == value;
      final showDot = switch (value) {
        NgSidebarTab.bots => (_bots?.unreadBotCount ?? 0) > 0,
        NgSidebarTab.sessions => widget.model.unreadCount > 0,
      };
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          if (_tab == value) return;
          setState(() => _tab = value);
          widget.onTabChanged?.call(value);
          if (value == NgSidebarTab.bots) _bots!.query = _search.text;
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? c.thumb : Colors.transparent,
            borderRadius: BorderRadius.circular(NgRadii.full),
          ),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Text(
                label,
                style: NgType.caption.copyWith(
                  color: selected ? c.text : c.text3,
                ),
              ),
              if (showDot)
                Positioned(
                  right: -5,
                  top: -3,
                  child: Container(
                    key: Key(
                      value == NgSidebarTab.bots
                          ? 'ng-bots-unread-dot'
                          : 'ng-sessions-unread-dot',
                    ),
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: c.accentText,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    }

    return Container(
      key: const Key('ng-sidebar-tabs'),
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: c.well,
        borderRadius: BorderRadius.circular(NgRadii.full),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          tab(NgSidebarTab.sessions, ngL.ng_sessions),
          tab(NgSidebarTab.bots, ngL.ng_bots),
        ],
      ),
    );
  }

  Widget _filters(NgColors c, int waiting) {
    Widget chip(NgSidebarFilter f, String label) => Padding(
      padding: const EdgeInsets.only(right: 6),
      child: ChoiceChip(
        label: Text(label),
        selected: _filter == f,
        showCheckmark: false,
        labelStyle: NgType.label.copyWith(
          color: _filter == f ? c.text : c.text3,
        ),
        selectedColor: c.thumb,
        backgroundColor: Colors.transparent,
        side: BorderSide(color: _filter == f ? c.strokeStrong : c.stroke),
        shape: const StadiumBorder(),
        onSelected: (_) {
          setState(() {
            _filter = f;
            _visible = _rowCap;
          });
          widget.model.browseMachine(f);
        },
      ),
    );
    // Scrolls sideways when translated labels don't fit the drawer.
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        children: [
          chip(NgSidebarFilter.all, ngL.ng_all),
          chip(NgSidebarFilter.running, ngL.ng_running),
          chip(
            NgSidebarFilter.needsYou,
            waiting > 0 ? ngL.ng_needs_you(waiting) : ngL.ng_needs_you_2,
          ),
          chip(
            NgSidebarFilter.crons,
            AppLocalizations.of(context)?.crons ?? 'Crons',
          ),
          chip(NgSidebarFilter.kanban, ngL.ng_kanban),
        ],
      ),
    );
  }

  Widget _tile(NgColors c, Session s, Set<String> needsYou) {
    final selected = s.id == widget.currentSessionId;
    final waiting = needsYou.contains(s.id);
    final attention = selected
        ? NgChatAttention.none
        : widget.model.attentionOf(s, needsYou: needsYou);
    final marked = attention != NgChatAttention.none;
    final (Color tone, Color tint, String label) = switch (attention) {
      NgChatAttention.waiting => (
        c.warning,
        c.warningSoft,
        ngL.ng_hermes_is_waiting_for_you,
      ),
      NgChatAttention.finished => (
        c.success,
        c.successSoft,
        ngL.ng_unread_finished,
      ),
      NgChatAttention.updates => (
        c.accent,
        c.accentSoft,
        ngL.ng_unread_updates,
      ),
      NgChatAttention.none => (c.accent, Colors.transparent, ''),
    };
    final time = Text(
      ngAgo(ngSessionTime(s)),
      style: NgType.caption.copyWith(
        color: marked ? c.text2 : c.textMuted,
        fontWeight: marked ? FontWeight.w600 : null,
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: _NgRowActions(
        alwaysShow: selected && _desktopPointer,
        onMenu: (at) => _actions(s, at: at),
        builder: (context, showMore, openMenu) => Material(
          key: ValueKey(
            'ng-session-${s.id}${marked ? '-${attention.name}' : ''}',
          ),
          color: selected ? c.accentSoft : tint,
          borderRadius: BorderRadius.circular(NgRadii.sm),
          child: Stack(
            children: [
              InkWell(
                borderRadius: BorderRadius.circular(NgRadii.sm),
                onTap: () => widget.onOpen(s),
                onLongPress: () => _actions(s),
                onSecondaryTapUp: (d) => openMenu(d.globalPosition),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
                  child: Row(
                    children: [
                      if (waiting)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: Icon(
                            Icons.pan_tool_alt,
                            size: 15,
                            color: c.warning,
                          ),
                        )
                      else if (widget.model.isRunning(s))
                        Padding(
                          padding: const EdgeInsets.only(right: 10),
                          child: NgRunningIndicator(color: c.accent),
                        ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              children: [
                                if (s.source.trim().isNotEmpty) ...[
                                  NgSessionSourceBadge(source: s.source),
                                  const SizedBox(width: 6),
                                ],
                                Expanded(
                                  child: Text(
                                    ngSessionTitle(s),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: NgType.label.copyWith(
                                      color: selected || marked
                                          ? c.text
                                          : c.text2,
                                      fontWeight: marked
                                          ? FontWeight.w700
                                          : selected
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 1),
                            Text(
                              widget.model.profileLabelOf(s),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: NgType.caption.copyWith(
                                color: marked ? c.text2 : c.textMuted,
                                fontWeight: marked ? FontWeight.w600 : null,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      // The ⋯ button takes the time's place rather than
                      // adding width, so the title never moves.
                      Visibility(
                        visible: !showMore,
                        maintainSize: true,
                        maintainAnimation: true,
                        maintainState: true,
                        child: time,
                      ),
                      if (marked)
                        Padding(
                          padding: const EdgeInsets.only(left: 8),
                          child: Semantics(
                            label: label,
                            child: Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                color: tone,
                                shape: BoxShape.circle,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              if (showMore)
                Positioned(
                  top: 0,
                  bottom: 0,
                  // Over the time, clear of the unread dot.
                  right: marked ? 20 : 4,
                  child: Center(
                    child: Builder(
                      builder: (context) => IconButton(
                        key: ValueKey('ng-session-more-${s.id}'),
                        tooltip: ngL.chat_actions,
                        icon: const Icon(Icons.more_horiz),
                        iconSize: 18,
                        color: c.text2,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints.tightFor(
                          width: 28,
                          height: 28,
                        ),
                        style: IconButton.styleFrom(
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: () {
                          final box = context.findRenderObject()! as RenderBox;
                          openMenu(
                            box.localToGlobal(box.size.bottomLeft(Offset.zero)),
                          );
                        },
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _newChatPill(NgColors c) {
    return FilledButton.icon(
      key: const Key('ng-new-chat-pill'),
      style: FilledButton.styleFrom(
        backgroundColor: c.accent,
        foregroundColor: c.onAccent,
        shape: const StadiumBorder(),
        elevation: 6,
        shadowColor: c.accent.withValues(alpha: 0.45),
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
      ),
      onPressed: _newChatPressed,
      icon: const Icon(Icons.edit_square, size: 18),
      label: Text(ngL.ng_new_chat),
    );
  }

  Widget _backendStatus(NgColors c, NgScope scope) {
    final state = scope.gateway.state;
    final tone = state.isConnected ? c.success : c.warning;
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(top: BorderSide(color: c.stroke)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
      child: Row(
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: tone, shape: BoxShape.circle),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '${ngL.ng_agent_gateway}: ${state.label}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: NgType.caption.copyWith(color: c.text2),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            flex: 2,
            child: Text(
              scope.gateway.url.display,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.right,
              style: NgType.caption.copyWith(color: c.text3),
            ),
          ),
        ],
      ),
    );
  }
}

/// The right sidebar: destination shortcuts that used to sit above the chat
/// list. Opened by swiping in from the right edge.
class NgDestinationsSidebar extends StatelessWidget {
  const NgDestinationsSidebar({super.key, required this.onDestination});

  final ValueChanged<NgDestination> onDestination;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final scope = NgScope.of(context);
    return Drawer(
      backgroundColor: Colors.transparent,
      width: 320,
      shape: const RoundedRectangleBorder(),
      // Match the sessions drawer: the same soft accent glow behind the top
      // edge, including the gateway header, instead of a flat Classic sheet.
      child: NgGlassSurface(
        color: c.sidebar,
        child: NgGlow(
          child: SafeArea(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 20),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 4, 4, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 42,
                            height: 42,
                            decoration: BoxDecoration(
                              color: c.accentSoft,
                              borderRadius: BorderRadius.circular(NgRadii.md),
                            ),
                            child: Icon(
                              Icons.hub_outlined,
                              size: 21,
                              color: c.accentText,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Hermes Gateway',
                                  style: NgType.heading.copyWith(color: c.text),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  scope.gateway.url.display,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: NgType.caption.copyWith(
                                    color: c.text3,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      const _GatewaySelector(),
                    ],
                  ),
                ),
                _DestinationSection(
                  label: 'Workspace',
                  children: [
                    _DestinationRow(
                      icon: Icons.schedule,
                      title: ngL.ng_scheduled,
                      subtitle: 'Cron jobs and one-off runs',
                      destination: NgDestination.scheduled,
                      onDestination: onDestination,
                    ),
                    _DestinationRow(
                      icon: Icons.view_kanban_outlined,
                      title: ngL.ng_kanban,
                      subtitle: 'Tasks, boards and progress',
                      destination: NgDestination.kanban,
                      onDestination: onDestination,
                    ),
                    _DestinationRow(
                      icon: Icons.insights_outlined,
                      title: ngL.ng_insights,
                      subtitle: 'Usage and activity',
                      destination: NgDestination.insights,
                      onDestination: onDestination,
                    ),
                  ],
                ),
                _DestinationSection(
                  label: 'Library',
                  children: [
                    _DestinationRow(
                      icon: Icons.auto_awesome_outlined,
                      title: 'Artifacts',
                      subtitle: 'Generated files from every chat',
                      destination: NgDestination.artifacts,
                      onDestination: onDestination,
                    ),
                    _DestinationRow(
                      icon: Icons.archive_outlined,
                      title: ngL.ng_archived,
                      subtitle: 'Chats you put away',
                      destination: NgDestination.archived,
                      onDestination: onDestination,
                    ),
                    _DestinationRow(
                      icon: Icons.extension_outlined,
                      title: ngL.ng_capabilities,
                      subtitle: 'Tools, skills and plugins',
                      destination: NgDestination.capabilities,
                      onDestination: onDestination,
                    ),
                    _DestinationRow(
                      icon: Icons.pets_outlined,
                      title: ngL.ng_pets,
                      subtitle: 'Your gateway mascot',
                      destination: NgDestination.pets,
                      onDestination: onDestination,
                    ),
                  ],
                ),
                _DestinationSection(
                  label: 'App',
                  children: [
                    _DestinationRow(
                      icon: Icons.apps,
                      title: ngL.ng_more,
                      subtitle: 'Every other surface',
                      destination: NgDestination.more,
                      onDestination: onDestination,
                    ),
                    _DestinationRow(
                      icon: Icons.settings_outlined,
                      title: ngL.ng_settings,
                      subtitle: 'Connection and appearance',
                      destination: NgDestination.settings,
                      onDestination: onDestination,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Desktop destination menu, anchored under the top-right header actions.
///
/// Replaces the mobile right-side drawer: on a wide window the same
/// destinations open as a compact popover menu instead of a full-height sheet.
Future<void> showNgDestinationsMenu(
  BuildContext context, {
  required ValueChanged<NgDestination> onDestination,
}) async {
  final c = NgColors.of(context);
  final size = MediaQuery.sizeOf(context);
  final width = size.width < 900 ? size.width - 32 : 320.0;
  final selected = await showMenu<NgDestination>(
    context: context,
    color: c.sheet,
    elevation: 18,
    position: RelativeRect.fromLTRB(
      size.width - width - 16,
      52,
      16,
      size.height - 560,
    ),
    constraints: BoxConstraints(minWidth: width, maxWidth: width),
    items: [
      _destMenuItem(
        c,
        NgDestination.scheduled,
        Icons.schedule,
        ngL.ng_scheduled,
      ),
      _destMenuItem(
        c,
        NgDestination.kanban,
        Icons.view_kanban_outlined,
        ngL.ng_kanban,
      ),
      _destMenuItem(
        c,
        NgDestination.insights,
        Icons.insights_outlined,
        ngL.ng_insights,
      ),
      const PopupMenuDivider(),
      _destMenuItem(
        c,
        NgDestination.artifacts,
        Icons.auto_awesome_outlined,
        'Artifacts',
      ),
      _destMenuItem(
        c,
        NgDestination.archived,
        Icons.archive_outlined,
        ngL.ng_archived,
      ),
      _destMenuItem(
        c,
        NgDestination.capabilities,
        Icons.extension_outlined,
        ngL.ng_capabilities,
      ),
      _destMenuItem(c, NgDestination.pets, Icons.pets_outlined, ngL.ng_pets),
      const PopupMenuDivider(),
      _destMenuItem(c, NgDestination.more, Icons.apps, ngL.ng_more),
      _destMenuItem(
        c,
        NgDestination.settings,
        Icons.settings_outlined,
        ngL.ng_settings,
      ),
    ],
  );
  if (selected != null) onDestination(selected);
}

PopupMenuItem<NgDestination> _destMenuItem(
  NgColors c,
  NgDestination destination,
  IconData icon,
  String label,
) => PopupMenuItem<NgDestination>(
  value: destination,
  height: 46,
  child: Row(
    children: [
      Icon(icon, size: 18, color: c.text2),
      const SizedBox(width: 12),
      Expanded(
        child: Text(
          label,
          style: NgType.body.copyWith(color: c.text),
          overflow: TextOverflow.ellipsis,
        ),
      ),
    ],
  ),
);

class _GatewaySelector extends StatelessWidget {
  const _GatewaySelector();

  Future<void> _choose(BuildContext context) async {
    final scope = NgScope.of(context);
    final current = scope.connection;
    final chosen = await showNgSheet<String>(
      context,
      builder: (ctx) {
        final c = NgColors.of(ctx);
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Hermes Gateway',
                    style: NgType.heading.copyWith(color: c.text),
                  ),
                ),
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final saved in scope.connections)
                      ListTile(
                        key: Key('ng-gateway-${saved.id}'),
                        leading: Icon(
                          Icons.dns_outlined,
                          color: saved.id == current.id ? c.accent : c.text3,
                        ),
                        title: Text(
                          saved.label,
                          style: TextStyle(color: c.text),
                        ),
                        subtitle: Text(
                          saved.gatewayProfile == null ||
                                  saved.gatewayProfile!.trim().isEmpty
                              ? saved.host
                              : '${saved.host} · ${saved.gatewayProfile}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: NgType.caption.copyWith(color: c.text3),
                        ),
                        trailing: saved.id == current.id
                            ? Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.check, color: c.accent),
                                  const SizedBox(width: 6),
                                  Text(
                                    ngL.ng_in_use,
                                    style: NgType.caption.copyWith(
                                      color: c.accentText,
                                    ),
                                  ),
                                ],
                              )
                            : null,
                        onTap: () => Navigator.of(ctx).pop(saved.id),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
    if (chosen == null || !context.mounted || chosen == current.id) return;
    try {
      await scope.switchTo(chosen);
    } catch (e) {
      if (context.mounted) ngToast(context, '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final scope = NgScope.of(context);
    final current = scope.connection;
    return Material(
      color: c.surface,
      borderRadius: BorderRadius.circular(NgRadii.md),
      child: InkWell(
        key: const Key('ng-gateway-selector'),
        borderRadius: BorderRadius.circular(NgRadii.md),
        onTap: () => _choose(context),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: c.well,
                  borderRadius: BorderRadius.circular(NgRadii.sm),
                ),
                child: Icon(Icons.dns_outlined, size: 17, color: c.accentText),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      current.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: NgType.label.copyWith(
                        color: c.text,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      scope.connections.length > 1
                          ? '${scope.connections.length} saved gateways'
                          : 'Saved gateway',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: NgType.caption.copyWith(color: c.text3),
                    ),
                  ],
                ),
              ),
              Icon(Icons.expand_more, size: 18, color: c.text3),
            ],
          ),
        ),
      ),
    );
  }
}

class _DestinationSection extends StatelessWidget {
  const _DestinationSection({required this.label, required this.children});

  final String label;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 14, 6, 8),
          child: Text(
            label.toUpperCase(),
            style: NgType.eyebrow.copyWith(color: c.text3),
          ),
        ),
        ...children,
        const SizedBox(height: 2),
      ],
    );
  }
}

class _DestinationRow extends StatelessWidget {
  const _DestinationRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.destination,
    required this.onDestination,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final NgDestination destination;
  final ValueChanged<NgDestination> onDestination;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: c.surface,
        borderRadius: BorderRadius.circular(NgRadii.md),
        child: InkWell(
          key: Key('ng-destination-${destination.name}'),
          borderRadius: BorderRadius.circular(NgRadii.md),
          onTap: () => onDestination(destination),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: c.well,
                    borderRadius: BorderRadius.circular(NgRadii.sm),
                  ),
                  child: Icon(icon, size: 19, color: c.accentText),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: NgType.label.copyWith(
                          color: c.text,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: NgType.caption.copyWith(color: c.text3),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Icon(Icons.chevron_right, size: 18, color: c.textMuted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Tracks whether a chat row is under a mouse, holds keyboard focus or has
/// its menu open, which is when its ⋯ button shows, and opens the row's menu
/// from the keyboard (Shift+F10 or the context-menu key). Touch never hovers,
/// so a phone's rows look exactly as they did.
class _NgRowActions extends StatefulWidget {
  const _NgRowActions({
    required this.alwaysShow,
    required this.onMenu,
    required this.builder,
  });

  /// Show the ⋯ button even without hover or focus.
  final bool alwaysShow;

  /// Opens the row's menu at a global point and runs the chosen action.
  final Future<void> Function(Offset at) onMenu;

  /// Builds the row; `openMenu` opens its menu at a global point.
  final Widget Function(
    BuildContext context,
    bool showMore,
    ValueChanged<Offset> openMenu,
  )
  builder;

  @override
  State<_NgRowActions> createState() => _NgRowActionsState();
}

class _NgRowActionsState extends State<_NgRowActions> {
  bool _hovered = false;
  bool _focused = false;
  bool _menuOpen = false;

  void _update({bool? hovered, bool? focused, bool? menuOpen}) {
    if (!mounted) return;
    setState(() {
      _hovered = hovered ?? _hovered;
      _focused = focused ?? _focused;
      _menuOpen = menuOpen ?? _menuOpen;
    });
  }

  /// Keeps the ⋯ button up while its menu (and the chosen action) is open.
  Future<void> _openMenu(Offset at) async {
    _update(menuOpen: true);
    try {
      await widget.onMenu(at);
    } finally {
      _update(menuOpen: false);
    }
  }

  void _keyboardMenu() {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    _openMenu(box.localToGlobal(box.size.bottomLeft(const Offset(12, 0))));
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => _update(hovered: true),
    onExit: (_) => _update(hovered: false),
    child: Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) => _update(focused: focused),
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.f10, shift: true):
              _keyboardMenu,
          const SingleActivator(LogicalKeyboardKey.contextMenu): _keyboardMenu,
        },
        child: widget.builder(
          context,
          widget.alwaysShow || _hovered || _focused || _menuOpen,
          _openMenu,
        ),
      ),
    ),
  );
}
