// NextGen Bots roster. Desktop gets this from profiles.list plus the
// hermes-bots ui_meta projection; group chats are part of the Bots surface,
// never the Sessions list. All calls go through the profile-aware gateway
// socket so a live profile switch rebuilds this model with the shell.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../ui/nextgen_scope.dart';
import 'ng_avatar_cache.dart';

class NgBot {
  const NgBot({
    required this.name,
    required this.title,
    required this.section,
    required this.description,
    required this.preview,
    required this.lastActiveMs,
    required this.hasAvatar,
    this.canonicalActiveMs = 0,
    this.lastSessionActiveMs = 0,
    this.workerActiveMs = 0,
    this.sessionId,
    this.sessionTitle,
    this.model,
    this.meta = const <String, dynamic>{},
    this.revision,
  });

  final String name;
  final String title;
  final String section;
  final String description;
  final String preview;
  final int lastActiveMs;
  final bool hasAvatar;

  /// The canonical "Bot Chat" activity, which hidden deliveries touch.
  final int canonicalActiveMs;

  /// Activity of the newest ordinary session on the bot's profile.
  final int lastSessionActiveMs;

  /// Heartbeat of the newest kanban/tool worker on this profile. Workers stay
  /// out of conversation lists, so this is the only sign a profile is busy.
  final int workerActiveMs;

  /// The clock the unread watermark follows: the canonical chat when there is
  /// one, otherwise the newest ordinary session.
  int get activityMs =>
      canonicalActiveMs > 0 ? canonicalActiveMs : lastSessionActiveMs;
  final String? sessionId;
  final String? sessionTitle;
  final String? model;

  /// The profile's `ui_meta['hermes-bots']` map, carried so an edit writes back
  /// the fields this client doesn't own (section, colour, pin).
  final Map<String, dynamic> meta;

  /// Compare-and-swap revision for that key; null on gateways that don't send it.
  final int? revision;

  /// Desktop's folder identity for this bot, when it carries one.
  String? get sectionId {
    final id = meta['sectionId']?.toString().trim() ?? '';
    return id.isEmpty ? null : id;
  }
}

class NgGroupMessage {
  const NgGroupMessage({
    required this.author,
    required this.text,
    required this.atMs,
    required this.isUser,
    this.pending = false,
    this.failed = false,
  });

  final String author;
  final String text;
  final int atMs;
  final bool isUser;
  final bool pending;
  final bool failed;
}

class NgGroupChat {
  const NgGroupChat({
    required this.id,
    required this.name,
    required this.preview,
    required this.lastActiveMs,
    required this.members,
    required this.messages,
    required this.gatewayRoom,
    this.roomId,
    this.memberProfiles = const <String, String>{},
    this.sessionIds = const <String, String>{},
  });

  final String id;
  final String name;
  final String preview;
  final int lastActiveMs;
  final List<String> members;
  final List<NgGroupMessage> messages;
  final bool gatewayRoom;
  final String? roomId;

  /// Room handle → gateway profile. Mirrored rooms store one bot profile per
  /// member; hosted rooms use the `profile` from their roster row.
  final Map<String, String> memberProfiles;

  /// Profile → stored hidden session id, from the Desktop room mirror.
  final Map<String, String> sessionIds;

  /// Compatibility name for callers that only need display handles.
  List<String> get memberNames => members;
}

class NgBotsModel extends ChangeNotifier {
  NgBotsModel(this.scope) {
    _sectionOrder = _readSectionOrder(scope);
    _restoreCache();
  }

  NgScope scope;

  static List<String> _readSectionOrder(NgScope scope) {
    try {
      final raw = scope.prefs.getStringList(_sectionOrderKey(scope));
      if (raw == null) return const [];
      final seen = <String>{};
      return [
        for (final name in raw)
          if (name.trim().isNotEmpty && seen.add(name)) name,
      ];
    } catch (_) {
      return const [];
    }
  }

  static String _cacheKey(NgScope scope) =>
      'nextgen_bots_cache.${scope.connection.id}.'
      '${scope.connection.gatewayProfile ?? ''}.'
      '${scope.gateway.url.display}';

  static String _sectionOrderKey(NgScope scope) =>
      'nextgen_bots_section_order.${scope.connection.id}.'
      '${scope.connection.gatewayProfile ?? ''}.'
      '${scope.gateway.url.display}';

  static const _cacheVersion = 1;

  /// This device's folder order for the current scope. Desktop keeps the
  /// section list locally (bots are only filed by id); the same idea keeps the
  /// NextGen folder order stable even as bots move in and out.
  List<String> _sectionOrder = const [];

  /// Folded folders for this visit. Never persisted: a fresh launch opens
  /// every folder, as on Desktop.
  final Set<String> _collapsedSections = <String>{};

  /// Rebuild the roster from the last raw `profiles.list`/`groups.list` rows
  /// so Bots has content on the first frame instead of waiting for the socket.
  void _restoreCache() {
    try {
      final raw = scope.prefs.getString(_cacheKey(scope));
      if (raw == null || raw.isEmpty) return;
      final data = jsonDecode(raw);
      if (data is! Map) return;
      final rows = (data['profiles'] as List?)
          ?.whereType<Map>()
          .map(_map)
          .toList(growable: false);
      if (rows == null || rows.isEmpty) return;
      _bots = [for (final row in rows) _botFrom(row)]
        ..sort((a, b) => b.lastActiveMs.compareTo(a.lastActiveMs));
      // Paint last session's avatars now, while the roster is still being
      // fetched from the gateway. The network result only fills the gaps.
      unawaited(_primeCachedAvatars());
      final rooms = (data['rooms'] as List?)
          ?.whereType<Map>()
          .map(_map)
          .toList(growable: false);
      _groups = [
        ..._groupsFromProfiles(rows),
        if (rooms != null)
          ...rooms
              .where((r) => r['disbanded_at'] == null)
              .map(_remoteGroup)
              .whereType<NgGroupChat>(),
      ]..sort((a, b) => b.lastActiveMs.compareTo(a.lastActiveMs));
    } catch (_) {
      // A corrupt cache is only a missing cache; the network refresh wins.
    }
  }

  void _saveCache(
    List<Map<String, dynamic>> rows,
    List<Map<String, dynamic>> rooms,
  ) {
    try {
      final data = <String, dynamic>{
        'v': _cacheVersion,
        'profiles': rows,
        'rooms': rooms,
      };
      unawaited(scope.prefs.setString(_cacheKey(scope), jsonEncode(data)));
    } catch (_) {
      // Persisting is best effort; the gateway list is authoritative.
    }
  }

  List<NgBot> _bots = const [];
  List<NgGroupChat> _groups = const [];
  final Map<String, Uint8List> _avatars = {};
  final Set<String> _avatarRequests = {};
  final Set<String> _primedAvatars = {};
  final Map<String, int> _watermarks = {};
  final Set<String> _unread = {};
  bool _unreadSeeded = false;
  String? _activeBot;
  bool paused = false;
  String _query = '';
  bool _loading = false;
  String? _error;
  Timer? _poll;

  /// The running state a chat controller already knows for [id], or null when
  /// this app has not loaded that chat.
  bool? Function(String id)? isKnownRunning;

  /// A bot is busy when its open chat is mid-turn, or when a delegated worker
  /// on its profile still heartbeats. Desktop uses a wider window for workers
  /// (one missed 60s heartbeat) than for an ordinary live chat. A bot whose
  /// chat this app has not loaded falls back to the canonical/last-session
  /// recency window, mirroring the Sessions tab's liveness fallback.
  bool isRunning(NgBot bot) {
    final id = bot.sessionId;
    final known = id != null && id.isNotEmpty ? isKnownRunning?.call(id) : null;
    // A loaded chat that is mid-turn spins at once.
    if (known == true) return true;
    final now = DateTime.now().millisecondsSinceEpoch;
    // Workers never appear in the chat list, so their heartbeat is the only
    // sign a profile is busy — even when its canonical chat is loaded and idle.
    if (bot.workerActiveMs > 0 && now - bot.workerActiveMs < 150 * 1000) {
      return true;
    }
    // A loaded chat that is not running must stop the spinner at once.
    if (known == false) return false;
    final activity = bot.activityMs;
    return activity > 0 && now - activity < 90 * 1000;
  }

  /// Wakes the pane when a chat's running state changes, without a round trip.
  void poke() => notifyListeners();

  List<NgBot> get bots => _bots;
  List<NgGroupChat> get groups => _groups;
  bool get loading => _loading;
  String? get error => _error;

  String get query => _query;
  set query(String value) {
    final q = value.trim().toLowerCase();
    if (q == _query) return;
    _query = q;
    notifyListeners();
  }

  List<NgBot> get filteredBots {
    if (_query.isEmpty) return _bots;
    return _bots
        .where(
          (b) =>
              b.name.toLowerCase().contains(_query) ||
              b.title.toLowerCase().contains(_query) ||
              b.description.toLowerCase().contains(_query) ||
              b.preview.toLowerCase().contains(_query),
        )
        .toList(growable: false);
  }

  List<NgGroupChat> get filteredGroups {
    if (_query.isEmpty) return _groups;
    return _groups
        .where(
          (g) =>
              g.name.toLowerCase().contains(_query) ||
              g.preview.toLowerCase().contains(_query) ||
              g.members.any((m) => m.toLowerCase().contains(_query)),
        )
        .toList(growable: false);
  }

  /// Folder names in the order the user arranged them. Named folders keep
  /// their saved order; folders this device has not seen yet follow in name
  /// order. Unassigned is not a folder and always comes last.
  List<String> get sectionNames {
    final present = <String>{
      for (final bot in filteredBots)
        if (bot.section != 'unassigned') bot.section,
    };
    final names = <String>[];
    final seen = <String>{};
    for (final name in _sectionOrder) {
      if (present.contains(name) && seen.add(name)) names.add(name);
    }
    final extra = present.where((name) => !seen.contains(name)).toList()
      ..sort();
    return [...names, ...extra];
  }

  /// Section name -> bots, with named sections in their saved order before
  /// Unassigned.
  Map<String, List<NgBot>> get botSections {
    final map = <String, List<NgBot>>{};
    for (final bot in filteredBots) {
      (map.putIfAbsent(bot.section, () => <NgBot>[])).add(bot);
    }
    final ordered = <String, List<NgBot>>{};
    for (final key in sectionNames) {
      final bots = map[key];
      if (bots != null) ordered[key] = bots;
    }
    final loose = map['unassigned'];
    if (loose != null) ordered['unassigned'] = loose;
    return ordered;
  }

  /// Whether [name] is folded for this visit.
  bool isSectionCollapsed(String name) => _collapsedSections.contains(name);

  /// Folds or unfolds [name] for this visit.
  void toggleSection(String name) {
    if (!_collapsedSections.remove(name)) _collapsedSections.add(name);
    notifyListeners();
  }

  /// Moves the folder at [oldIndex] to [newIndex] among the named folders.
  /// [newIndex] is the insertion index after the moved folder is removed.
  /// Unassigned is not reorderable.
  void reorderSection(int oldIndex, int newIndex) {
    final names = sectionNames;
    if (oldIndex < 0 || oldIndex >= names.length) return;
    final target = newIndex.clamp(0, names.length - 1);
    if (target == oldIndex) return;
    final next = [...names];
    final name = next.removeAt(oldIndex);
    next.insert(target, name);
    _sectionOrder = next;
    unawaited(scope.prefs.setStringList(_sectionOrderKey(scope), next));
    notifyListeners();
  }

  void startPolling() {
    if (_poll != null) return;
    // A pane calls this from initState. Let the current build finish before
    // refresh() flips loading and notifies listeners.
    unawaited(Future<void>.microtask(refresh));
    _poll = Timer.periodic(const Duration(seconds: 10), (_) {
      if (paused) return;
      unawaited(refresh());
    });
  }

  void stopPolling() {
    _poll?.cancel();
    _poll = null;
  }

  @override
  void dispose() {
    stopPolling();
    super.dispose();
  }

  void adoptScope(NgScope next) {
    if (identical(scope.gateway, next.gateway)) return;
    _bots = const [];
    _groups = const [];
    _avatars.clear();
    _avatarRequests.clear();
    _primedAvatars.clear();
    _watermarks.clear();
    _unread.clear();
    _collapsedSections.clear();
    _unreadSeeded = false;
    _activeBot = null;
    _error = null;
    scope = next;
    _sectionOrder = _readSectionOrder(next);
    _restoreCache();
    notifyListeners();
  }

  static Map<String, dynamic> _map(Object? value) =>
      value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};

  static int _seconds(Object? value) {
    final n = value is num ? value : num.tryParse(value?.toString() ?? '');
    return n == null ? 0 : (n * 1000).round();
  }

  static Map<String, String> _sessionIds(
    Object? value,
    Map<String, String> memberProfiles,
  ) {
    final out = <String, String>{};
    for (final entry in _map(value).entries) {
      final id = entry.value?.toString();
      if (id == null || id.isEmpty) continue;
      final key = entry.key.toString();
      final member = key.contains('::') ? key.split('::').last : key;
      final profile = memberProfiles[member] ?? member;
      out[profile] = id;
    }
    return out;
  }

  /// Reads avatars from the disk cache before the network roster arrives.
  /// Bots restored from prefs already have their `hasAvatar` flag, so their
  /// pictures can be painted while `profiles.list` is still in flight.
  Future<void> _primeCachedAvatars() async {
    final targets = [
      for (final bot in _bots)
        if (bot.hasAvatar &&
            !_avatars.containsKey(bot.name) &&
            !_primedAvatars.contains(bot.name))
          bot,
    ];
    if (targets.isEmpty) return;
    for (final bot in targets) {
      _primedAvatars.add(bot.name);
    }
    final results = await Future.wait(
      targets.map((b) => NgAvatarCache.read(scope.connection.id, b.name)),
    );
    var changed = false;
    for (var i = 0; i < targets.length; i++) {
      final bytes = results[i];
      if (bytes == null) continue;
      _avatars[targets[i].name] = bytes;
      changed = true;
    }
    if (changed) notifyListeners();
  }

  Future<void> refresh() async {
    if (_loading) return;
    _loading = true;
    _error = null;
    notifyListeners();
    // Disk I/O only: start here so cached pictures land before the gateway's
    // bot contents do, instead of only after the roster response completes.
    unawaited(_primeCachedAvatars());
    try {
      final result = await scope.gateway.call('profiles.list', {
        'include_sessions': true,
      });
      final rows = (result['profiles'] as List? ?? const [])
          .whereType<Map>()
          .map((r) => _map(r))
          .toList(growable: false);
      _bots = [for (final row in rows) _botFrom(row)]
        ..sort((a, b) => b.lastActiveMs.compareTo(a.lastActiveMs));
      _groups = _groupsFromProfiles(rows);
      var roomRows = <Map<String, dynamic>>[];
      try {
        final rooms = await scope.gateway.call('groups.list', {'limit': 100});
        roomRows = (rooms['rooms'] as List? ?? const [])
            .whereType<Map>()
            .map((r) => _map(r))
            .toList(growable: false);
        final remote = roomRows
            .where((r) => r['disbanded_at'] == null)
            .map(_remoteGroup)
            .whereType<NgGroupChat>();
        _groups = [..._groups, ...remote]
          ..sort((a, b) => b.lastActiveMs.compareTo(a.lastActiveMs));
      } catch (_) {
        // Older gateways have no hosted rooms; the mirrored rooms still work.
      }
      _saveCache(rows, roomRows);
      _trackUnread();
      for (final bot in _bots) {
        if (!bot.hasAvatar) {
          if (_avatars.remove(bot.name) != null) notifyListeners();
          unawaited(NgAvatarCache.remove(scope.connection.id, bot.name));
          continue;
        }
        if (_avatars.containsKey(bot.name)) continue;
        unawaited(_hydrateAvatar(bot));
      }
    } catch (e) {
      _error = '$e';
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  NgBot _botFrom(Map<String, dynamic> row) {
    final name = row['name']?.toString() ?? '';
    final botsMeta = _map(_map(row['ui_meta'])['hermes-bots']);
    final section = (botsMeta['sectionName']?.toString() ?? '').trim();
    final canonical = _map(row['canonical_session']);
    final last = _map(row['last_session']);
    final worker = _map(row['worker_session']);
    final previewSource = canonical.isNotEmpty ? canonical : last;
    final canonicalMs = canonical.isNotEmpty
        ? _seconds(canonical['last_active'])
        : 0;
    final lastSessionMs = last.isNotEmpty ? _seconds(last['last_active']) : 0;
    final workerMs = worker.isNotEmpty ? _seconds(worker['last_active']) : 0;
    final lastMs = [
      _seconds(previewSource['last_active']),
      workerMs,
    ].reduce((a, b) => a > b ? a : b);
    final title = (botsMeta['title']?.toString() ?? '').trim().isNotEmpty
        ? (botsMeta['title']?.toString() ?? '').trim()
        : (row['display_name']?.toString() ?? '').trim().isNotEmpty
        ? (row['display_name']?.toString() ?? '').trim()
        : name;
    final preview =
        previewSource['preview']?.toString() ??
        (lastMs > 0 ? last['title']?.toString() ?? '' : '');
    final revisions = _map(row['ui_meta_revisions']);
    final revision = revisions['hermes-bots'];
    return NgBot(
      name: name,
      title: title.isEmpty ? name : title,
      section: section.isEmpty ? 'unassigned' : section,
      description: row['description']?.toString() ?? '',
      preview: preview,
      lastActiveMs: lastMs,
      hasAvatar: row['has_avatar'] == true,
      canonicalActiveMs: canonicalMs,
      lastSessionActiveMs: lastSessionMs,
      workerActiveMs: workerMs,
      sessionId:
          canonical['resolved_id']?.toString() ?? canonical['id']?.toString(),
      sessionTitle: canonical['title']?.toString(),
      model: row['model']?.toString(),
      meta: botsMeta,
      revision: revision is num ? revision.toInt() : null,
    );
  }

  /// Reads one profile row fresh from the gateway, bypassing the shared
  /// [refresh] guard: a compare-and-swap retry must not reuse a cached row.
  Future<Map<String, dynamic>?> _readRow(String name) async {
    final result = await scope.gateway.call('profiles.list', {
      'include_sessions': false,
    });
    for (final row
        in (result['profiles'] as List? ?? const []).whereType<Map>()) {
      final map = _map(row);
      if (map['name']?.toString() == name) return map;
    }
    return null;
  }

  static String? _imageMime(Uint8List bytes) {
    if (bytes.length > 3 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4e &&
        bytes[3] == 0x47) {
      return 'image/png';
    }
    if (bytes.length > 2 && bytes[0] == 0xff && bytes[1] == 0xd8) {
      return 'image/jpeg';
    }
    if (bytes.length > 11 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'image/webp';
    }
    return null;
  }

  /// Saves a bot's title, description and avatar the way Desktop's Edit Profile
  /// does: presentation in `ui_meta['hermes-bots']` (compare-and-swap), the
  /// role text as `description`, and the image in the profile asset store.
  ///
  /// Returns false when the user picked an image the gateway cannot store
  /// (PNG/JPEG/WebP under 2 MB).
  Future<bool> saveBot({
    required String name,
    required String title,
    required String description,
    String? sectionName,
    Uint8List? avatarBytes,
    bool removeAvatar = false,
  }) async {
    String? mime;
    if (avatarBytes != null && !removeAvatar) {
      mime = _imageMime(avatarBytes);
      if (mime == null || avatarBytes.length > 2000000) return false;
    }

    if (removeAvatar) {
      await scope.gateway.call('profiles.set_asset', {
        'name': name,
        'asset': 'avatar',
        'clear': true,
      });
      _avatars.remove(name);
      unawaited(NgAvatarCache.remove(scope.connection.id, name));
    } else if (avatarBytes != null) {
      await scope.gateway.call('profiles.set_asset', {
        'name': name,
        'asset': 'avatar',
        'data': 'data:$mime;base64,${base64Encode(avatarBytes)}',
      });
      _avatars[name] = avatarBytes;
      unawaited(NgAvatarCache.write(scope.connection.id, name, avatarBytes));
    }

    // Desktop files a bot by a stable folder id and shows the name; both live
    // in the bot's ui_meta. Reuse the id another member carries so a folder
    // made on Desktop keeps one identity, otherwise mint one for the name.
    String? sectionId;
    if (sectionName != null) {
      final wanted = sectionName.trim();
      if (wanted.isNotEmpty) {
        for (final bot in bots) {
          if (bot.name == name &&
              bot.section == wanted &&
              bot.sectionId != null) {
            sectionId = bot.sectionId;
            break;
          }
        }
        for (final bot in bots) {
          if (sectionId != null) break;
          if (bot.section == wanted && bot.sectionId != null) {
            sectionId = bot.sectionId;
          }
        }
        sectionId ??=
            'sec-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
      }
    }

    final firstRow = await _readRow(name);
    if (firstRow == null) {
      throw StateError('The gateway no longer lists $name.');
    }
    var row = firstRow;
    final cleanDescription = description.trim();
    for (var attempt = 0; attempt < 3; attempt++) {
      final current = _map(_map(row['ui_meta'])['hermes-bots']);
      final next = <String, dynamic>{...current};
      final cleanTitle = title.trim();
      if (cleanTitle.isEmpty) {
        next.remove('title');
      } else {
        next['title'] = cleanTitle;
      }
      if (sectionName != null) {
        final cleanSection = sectionName.trim();
        if (cleanSection.isEmpty) {
          next.remove('sectionName');
          next.remove('sectionId');
        } else {
          next['sectionName'] = cleanSection;
          next['sectionId'] = sectionId;
        }
      }
      if (removeAvatar) {
        next.remove('custom');
      } else if (avatarBytes != null) {
        next['custom'] = true;
      }
      final revisions = _map(row['ui_meta_revisions']);
      final revision = revisions['hermes-bots'];
      final params = <String, dynamic>{
        'name': name,
        'ui_meta': {'hermes-bots': next},
        // Description is not part of the CAS: send it once.
        if (attempt == 0) 'description': cleanDescription,
        if (revision is num)
          'ui_meta_expected_revisions': {'hermes-bots': revision.toInt()},
      };
      final result = await scope.gateway.call('profiles.configure', params);
      final applied = _map(result['applied']);
      final conflicts = applied['ui_meta_conflicts'];
      if (conflicts is! Map || conflicts.isEmpty) {
        if (applied['ui_meta'] == false) {
          throw StateError('The gateway did not save the bot profile.');
        }
        await refresh();
        return true;
      }
      final nextRow = await _readRow(name);
      if (nextRow == null) {
        throw StateError('The gateway no longer lists $name.');
      }
      row = nextRow;
    }
    throw StateError('$name changed on another device; try again.');
  }

  /// Renames a room. Hosted rooms go through `groups.rename`; Desktop-mirrored
  /// rooms are renamed in the default profile's `hermes-bots-groups` mirror.
  Future<void> renameGroup(NgGroupChat group, String name) async {
    final clean = name.trim();
    if (clean.isEmpty || clean == group.name) return;
    final roomId = group.roomId;
    if (group.gatewayRoom && roomId != null && roomId.isNotEmpty) {
      await scope.gateway.call('groups.rename', {
        'room_id': roomId,
        'event_id': const Uuid().v4(),
        'name': clean,
      });
    } else {
      await _writeGroupMirror(group, name: clean);
    }
    await refresh();
  }

  /// Creates a hosted room and returns its room id after the roster refresh.
  Future<String> createGroup(String name, List<String> members) async {
    final clean = name.trim();
    if (clean.isEmpty) {
      throw StateError('A group needs a name.');
    }
    final roomId = 'room-${const Uuid().v4()}';
    final roster = [
      for (final member in members)
        {
          'member_id': member,
          'profile': member,
          'handle': member,
          'target': {'kind': 'local', 'profile': member},
        },
    ];
    final result = await scope.gateway.call('groups.create', {
      'room_id': roomId,
      'name': clean,
      'members': roster,
    });
    await refresh();
    final id = _map(result['room'])['room_id']?.toString().trim() ?? '';
    return id.isEmpty ? roomId : id;
  }

  /// Deletes a room. Hosted rooms are disbanded; a mirrored room becomes a
  /// tombstone in the mirror so every client drops it.
  Future<void> deleteGroup(NgGroupChat group) async {
    final roomId = group.roomId;
    if (group.gatewayRoom && roomId != null && roomId.isNotEmpty) {
      await scope.gateway.call('groups.disband', {'room_id': roomId});
    } else {
      await _writeGroupMirror(group, deleted: true);
    }
    await refresh();
  }

  /// Rewrites one entry of the default profile's Desktop group mirror.
  /// Returns false when older gateways refuse the write.
  Future<bool> _writeGroupMirror(
    NgGroupChat group, {
    String? name,
    bool deleted = false,
  }) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      final listing = await scope.gateway.call('profiles.list', {
        'include_sessions': false,
      });
      final rows = (listing['profiles'] as List? ?? const [])
          .whereType<Map>()
          .map(_map)
          .toList(growable: false);
      if (rows.isEmpty) return false;
      var owner = rows.first;
      for (final row in rows) {
        if (row['is_default'] == true) {
          owner = row;
          break;
        }
      }
      final ownerName = owner['name']?.toString() ?? '';
      if (ownerName.isEmpty) return false;
      final mirror = _map(_map(owner['ui_meta'])['hermes-bots-groups']);
      final rooms = _map(mirror['rooms']);
      final key = group.id;
      final room = _map(rooms[key]);
      if (deleted) {
        final tombstones = _map(mirror['deleted']);
        tombstones[key] = true;
        mirror['deleted'] = tombstones;
        rooms.remove(key);
      } else if (name != null) {
        rooms[key] = <String, dynamic>{...room, 'name': name};
      } else {
        return false;
      }
      mirror['version'] = mirror['version'] ?? 3;
      mirror['updatedAt'] = DateTime.now().millisecondsSinceEpoch;
      mirror['rooms'] = rooms;
      final revisions = _map(owner['ui_meta_revisions']);
      final revision = revisions['hermes-bots-groups'];
      final result = await scope.gateway.call('profiles.configure', {
        'name': ownerName,
        'ui_meta': {'hermes-bots-groups': mirror},
        if (revision is num)
          'ui_meta_expected_revisions': {
            'hermes-bots-groups': revision.toInt(),
          },
      });
      final applied = _map(result['applied']);
      final conflicts = applied['ui_meta_conflicts'];
      if (conflicts is! Map || conflicts.isEmpty) {
        return applied['ui_meta'] != false;
      }
    }
    throw StateError('The group list changed on another device; try again.');
  }

  List<NgGroupChat> _groupsFromProfiles(List<Map<String, dynamic>> rows) {
    final out = <NgGroupChat>[];
    for (final row in rows) {
      final mirror = _map(_map(row['ui_meta'])['hermes-bots-groups']);
      final rooms = _map(mirror['rooms']);
      final deleted = _map(mirror['deleted']);
      for (final entry in rooms.entries) {
        final key = entry.key;
        if (deleted.containsKey(key)) continue;
        final room = _map(entry.value);
        final log = (room['log'] as List? ?? const [])
            .whereType<Map>()
            .map((m) => _map(m))
            .toList(growable: false);
        final messages = <NgGroupMessage>[];
        for (final m in log) {
          final from = _map(m['from']);
          messages.add(
            NgGroupMessage(
              author: from['name']?.toString() ?? '',
              text: m['text']?.toString() ?? '',
              atMs: (m['at'] is num)
                  ? (m['at'] as num).round()
                  : int.tryParse(m['at']?.toString() ?? '') ?? 0,
              isUser: from['kind']?.toString() == 'user',
            ),
          );
        }
        messages.sort((a, b) => a.atMs.compareTo(b.atMs));
        final last = messages.isEmpty ? null : messages.last;
        final preview = last == null
            ? ''
            : '${last.isUser ? 'You' : last.author}: ${last.text}';
        final memberRows = (room['members'] as List? ?? const [])
            .whereType<Map>()
            .map(_map)
            .toList(growable: false);
        final memberProfiles = <String, String>{
          for (final m in memberRows)
            if ((m['name']?.toString() ?? '').isNotEmpty)
              (m['name']?.toString() ?? ''):
                  (m['profile']?.toString() ??
                  m['handle']?.toString() ??
                  m['name']?.toString() ??
                  ''),
        };
        out.add(
          NgGroupChat(
            id: key,
            name: room['name']?.toString() ?? key,
            preview: preview,
            lastActiveMs: last?.atMs ?? 0,
            members: memberProfiles.keys.toList(growable: false),
            messages: messages,
            gatewayRoom: false,
            roomId: room['roomId']?.toString(),
            memberProfiles: memberProfiles,
            sessionIds: _sessionIds(room['sessions'], memberProfiles),
          ),
        );
      }
    }
    return out;
  }

  NgGroupChat? _remoteGroup(Map<String, dynamic> room) {
    final id = room['room_id']?.toString();
    if (id == null || id.isEmpty) return null;
    final event = _map(room['event'] ?? room['claim_event']);
    final payload = _map(event['payload']);
    final text = payload['text']?.toString() ?? '';
    final memberRows = (room['members'] as List? ?? const [])
        .whereType<Map>()
        .map(_map)
        .toList(growable: false);
    final memberProfiles = <String, String>{
      for (final m in memberRows)
        if ((m['handle']?.toString() ?? m['profile']?.toString() ?? '')
            .isNotEmpty)
          (m['handle']?.toString() ?? m['profile']?.toString() ?? ''):
              (m['profile']?.toString() ??
              m['display_name']?.toString() ??
              m['handle']?.toString() ??
              ''),
    };
    return NgGroupChat(
      id: 'canonical:$id',
      name: room['name']?.toString() ?? id,
      preview: text,
      lastActiveMs: _seconds(room['updated_at']),
      members: memberProfiles.keys.toList(growable: false),
      messages: const [],
      gatewayRoom: true,
      roomId: id,
      memberProfiles: memberProfiles,
      sessionIds: _sessionIds(room['sessions'], memberProfiles),
    );
  }

  Future<Uint8List?> loadAvatar(NgBot bot) async {
    final cached = _avatars[bot.name];
    if (cached != null) return cached;
    if (!_avatarRequests.add(bot.name)) return null;
    try {
      final reply = await scope.gateway.call('profiles.get_asset', {
        'name': bot.name,
        'asset': 'avatar',
      });
      if (reply['found'] != true) return null;
      final data = reply['data']?.toString() ?? '';
      final comma = data.indexOf(',');
      if (comma < 0 || comma + 1 >= data.length) return null;
      final bytes = base64Decode(data.substring(comma + 1));
      _avatars[bot.name] = bytes;
      unawaited(NgAvatarCache.write(scope.connection.id, bot.name, bytes));
      notifyListeners();
      return bytes;
    } catch (_) {
      return null;
    } finally {
      _avatarRequests.remove(bot.name);
    }
  }

  Uint8List? avatarBytes(String name) => _avatars[name];

  /// The bot whose canonical Bot Chat is [sessionId] on [profile]. Ordinary
  /// sessions on a bot's profile do not match.
  NgBot? botForCanonical(String? profile, String? sessionId) {
    if (profile == null || sessionId == null) return null;
    for (final bot in _bots) {
      if (bot.name == profile && bot.sessionId == sessionId) return bot;
    }
    return null;
  }

  NgBot? botNamed(String? profile) {
    if (profile == null) return null;
    for (final bot in _bots) {
      if (bot.name == profile) return bot;
    }
    return null;
  }

  Future<void> _hydrateAvatar(NgBot bot) async {
    final cached = await NgAvatarCache.read(scope.connection.id, bot.name);
    if (cached != null) {
      if (!_bots.any((b) => b.name == bot.name && b.hasAvatar)) return;
      _avatars[bot.name] = cached;
      notifyListeners();
      return;
    }
    await loadAvatar(bot);
  }

  /// Marks bots whose canonical chat moved past its watermark. The first pass
  /// after a scope settles only seeds the watermarks, so a fresh launch does
  /// not replay a bot's whole history as unread.
  void _trackUnread() {
    final seeding = !_unreadSeeded;
    _unreadSeeded = true;
    for (final bot in _bots) {
      final ts = bot.activityMs;
      final prev = _watermarks[bot.name] ?? 0;
      if (ts > prev) _watermarks[bot.name] = ts;
      if (seeding || ts <= prev || bot.name == _activeBot) continue;
      _unread.add(bot.name);
    }
  }

  /// The chat on screen: its activity is visible, so opening it clears the
  /// mark and moves the watermark to what the list already shows.
  void setActiveBot(String? name) {
    if (_activeBot == name) return;
    _activeBot = name;
    if (name != null) {
      _unread.remove(name);
      for (final bot in _bots) {
        if (bot.name != name) continue;
        final ts = bot.activityMs;
        if (ts > (_watermarks[name] ?? 0)) _watermarks[name] = ts;
        break;
      }
    }
    notifyListeners();
  }

  bool isBotUnread(String name) => _unread.contains(name);

  int get unreadBotCount => _unread.length;
}
