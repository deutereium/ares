// One Pets authority per NextGen gateway: gateway RPC, a revision-checked disk
// cache for the (multi-MB) spritesheet, and the activity → animation mapping.
//
// The gateway owns the pet and its config; this controller never invents a pet
// locally. Cache reads are shown immediately so opening Pets stays fast even
// when the gateway has to build or fetch a sheet.
import 'dart:async';
import 'dart:convert';
import 'dart:ui' show Offset;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/models/hermes_pet.dart';
import '../../core/services/pet_sprite_cache.dart';
import '../../core/services/pets_gateway_client.dart';
import '../../core/services/ws_client.dart';
import 'ng_json_cache.dart';
import 'nextgen_gateway.dart';

class NgPets extends ChangeNotifier {
  NgPets(this.gateway, SharedPreferences preferences) : _prefs = preferences {
    final connection = gateway.connection;
    final scope = sha256.convert(
      utf8.encode(
        jsonEncode([
          connection.toMap(),
          connection.apiKey,
          connection.dashboardPassword,
        ]),
      ),
    );
    connectionId = 'nextgen_$scope';
    _json = NgJsonCache(preferences, 'ng-pets.$connectionId');
    final stored = preferences.getStringList(_favouritesKey);
    if (stored != null) favourites.addAll(stored);
    client = PetsGatewayClient(_call);
    _eventSub = gateway.events.listen(_onEvent);
    _requestSub = gateway.serverRequests.listen(
      (_) => _setState(HermesPetState.waiting),
    );
  }

  /// The petdex manifest lives on the network and the gateway fetches it
  /// inline for a plain `pet.gallery`, so the background catalog refresh must
  /// never hold the page open. Local-only gallery calls are cheap.
  static const Duration _catalogTimeout = Duration(seconds: 12);

  /// A select may install (download) a pet before activating it, so it needs
  /// more headroom than the generic 30s socket deadline.
  static const Map<String, Duration> _methodTimeouts = {
    'pet.select': Duration(seconds: 90),
    'pet.info': Duration(seconds: 60),
    'pet.thumb': Duration(seconds: 45),
  };

  final NextGenGateway gateway;
  final SharedPreferences _prefs;
  late final String connectionId;
  late final NgJsonCache _json;
  late final PetsGatewayClient client;

  /// Slugs the user pinned, most useful first in the picker. Local-only: this
  /// is a per-connection convenience, not gateway state.
  final Set<String> favourites = <String>{};

  StreamSubscription<StreamEvent>? _eventSub;
  StreamSubscription<NgServerRequest>? _requestSub;
  Timer? _idleTimer;
  Timer? _eventTimer;
  Timer? _reconcileTimer;
  bool _closed = false;
  Future<void>? _loading;
  Future<void>? _sheetLoading;
  Future<void>? _galleryLoading;
  Future<void>? _catalogLoading;
  // Thumbnails are a long-handler RPC; a whole catalog's worth at once would
  // starve the gateway pool and make adopt/enable time out.
  static const int _maxThumbRequests = 2;
  final Set<String> _thumbInFlight = {};
  final Set<String> _thumbQueued = {};
  final List<HermesPetGalleryEntry> _thumbQueue = [];
  int _loadToken = 0;
  int _sheetToken = 0;
  int _mutating = 0;

  bool supported = false;
  bool loading = false;

  /// True while the installed-only gallery is being read from the gateway.
  bool galleryLoading = false;

  /// True while `pet.info` is building or downloading the active sheet.
  bool sheetLoading = false;

  /// True while the UI is showing bytes/metadata loaded from the local cache
  /// ahead of the live refresh.
  bool usingCache = false;

  Object? error;

  HermesPetMeta? meta;
  HermesPetInfo? info;
  Uint8List? sheetBytes;
  HermesPetGallery? gallery;
  final Map<String, Uint8List> thumbs = {};

  HermesPetState state = HermesPetState.idle;

  bool get enabled => meta?.enabled ?? info?.enabled ?? false;
  bool get hasSprite => enabled && info != null && sheetBytes != null;

  /// Where the chat mascot was last dropped, per connection. The overlay owns
  /// the clamp; here the value is just the last user-chosen point.
  Offset? prefsPosition() {
    final raw = _prefs.getString('ng-pets.$connectionId.chat-position');
    if (raw == null) return null;
    final parts = raw.split(',');
    if (parts.length != 2) return null;
    final x = double.tryParse(parts[0]);
    final y = double.tryParse(parts[1]);
    if (x == null || y == null || !x.isFinite || !y.isFinite) return null;
    return Offset(x, y);
  }

  void savePrefsPosition(Offset value) {
    unawaited(
      _prefs.setString(
        'ng-pets.$connectionId.chat-position',
        '${value.dx},${value.dy}',
      ),
    );
  }

  /// Cheap first load: cached metadata paints immediately, then a metadata
  /// probe decides whether the cached sheet is still current. The sheet and
  /// the gallery are refreshed in the background so the page never waits on
  /// multi-MB bytes or the petdex manifest.
  Future<void> load() {
    final existing = _loading;
    if (existing != null) return existing;
    final token = ++_loadToken;
    final future = _load(token).whenComplete(() {
      if (token == _loadToken) _loading = null;
    });
    _loading = future;
    return future;
  }

  Future<void> _load(int token) async {
    if (_closed) return;
    loading = true;
    var metaLoaded = false;
    try {
      _hydrate();
    } catch (_) {
      // A corrupt cache entry must not block the live refresh.
    }
    notifyListeners();
    try {
      final live = await client.meta();
      if (_closed || token != _loadToken) return;
      _applyMeta(live);
      supported = true;
      metaLoaded = true;
      error = null;
      unawaited(_json.write('meta', live.toJson()));
      _ensureActiveGallery();

      if (!live.enabled || live.slug == null || live.slug!.isEmpty) {
        info = null;
        sheetBytes = null;
        usingCache = false;
        // `pet.info.meta` hides the configured slug while the pet is off, so
        // the gallery is the only way to discover an installed default pet.
        unawaited(_loadConfiguredPet());
      } else {
        final cached = _readInfo();
        final reusable = cached != null && _sameSheet(cached, live);
        if (reusable && sheetBytes == null) {
          sheetBytes = await PetSpriteCache.readSheet(
            connectionId,
            live.slug!,
            live.spritesheetRevision ?? '',
          );
          if (_closed || token != _loadToken) return;
          if (sheetBytes != null) {
            info = cached;
            // Keep the server's scale even when geometry comes from cache.
            _applyMeta(live);
            usingCache = true;
            notifyListeners();
          }
        }
        if (sheetBytes == null) {
          // No bytes on disk, so do not ask the gateway to omit them.
          unawaited(refreshSheet());
        }
      }
    } on PetsUnsupportedException catch (e) {
      if (token != _loadToken) return;
      supported = false;
      error = e;
    } catch (e) {
      if (token != _loadToken) return;
      error = e;
    } finally {
      if (token == _loadToken) {
        loading = false;
        if (!_closed) notifyListeners();
      }
    }
    if (metaLoaded && !_closed && token == _loadToken) {
      unawaited(loadGallery());
    }
  }

  void _hydrate() {
    final rawMeta = _cached<Map<String, dynamic>>(
      'meta',
      const Duration(days: 30),
    );
    if (rawMeta != null) {
      meta = HermesPetMeta.fromJson(rawMeta);
      supported = true;
    }
    final rawInfo = _cached<Map<String, dynamic>>(
      'info',
      const Duration(days: 30),
    );
    if (rawInfo != null) info = HermesPetInfo.fromJson(rawInfo);
    final rawGallery = _cached<Map<String, dynamic>>(
      'gallery',
      const Duration(days: 1),
    );
    if (rawGallery != null) gallery = HermesPetGallery.fromJson(rawGallery);
    usingCache = info != null || gallery != null;
  }

  /// Fresh entry first; a stale one is still better than an empty Pets page
  /// when the gateway is slow or offline.
  T? _cached<T>(String key, Duration maxAge) =>
      _json.read<T>(key, maxAge: maxAge) ?? _json.peek<T>(key);

  HermesPetInfo? _readInfo() {
    final raw = _json.peek<Map<String, dynamic>>('info');
    if (raw == null) return null;
    try {
      return HermesPetInfo.fromJson(raw);
    } catch (_) {
      return null;
    }
  }

  void _applyMeta(HermesPetMeta value) {
    meta = value;
    // Scale can change without a new sheet; keep the cached geometry in sync
    // so the renderer picks up the server's size immediately.
    final current = info;
    if (current != null) {
      info = HermesPetInfo(
        enabled: value.enabled,
        slug: current.slug,
        displayName: value.displayName ?? current.displayName,
        mime: current.mime,
        spritesheetBase64: current.spritesheetBase64,
        spritesheetRevision: current.spritesheetRevision,
        frameWidth: current.frameWidth,
        frameHeight: current.frameHeight,
        framesPerState: current.framesPerState,
        framesByState: current.framesByState,
        framesByRow: current.framesByRow,
        loopMs: current.loopMs,
        scale: value.scale ?? current.scale,
        stateRows: current.stateRows,
      );
    }
  }

  bool _sameSheet(HermesPetInfo cached, HermesPetMeta live) {
    final revision = live.spritesheetRevision;
    if (revision == null ||
        revision.isEmpty ||
        revision != cached.spritesheetRevision) {
      return false;
    }
    return live.slug == null || live.slug == cached.slug;
  }

  /// Fetches renderer geometry and, when the revision moved, the sheet bytes.
  /// [knownRevision] makes the gateway omit unchanged bytes.
  Future<void> refreshSheet({String? knownRevision}) {
    final existing = _sheetLoading;
    if (existing != null) return existing;
    final token = ++_sheetToken;
    final future = _refreshSheet(knownRevision, token).whenComplete(() {
      if (token == _sheetToken) _sheetLoading = null;
    });
    _sheetLoading = future;
    return future;
  }

  Future<void> _refreshSheet(String? knownRevision, int token) async {
    if (_closed) return;
    sheetLoading = true;
    notifyListeners();
    try {
      final fresh = await client.info(knownRevision: knownRevision);
      if (_closed || token != _sheetToken) return;
      if (!fresh.enabled) {
        info = null;
        sheetBytes = null;
        usingCache = false;
        return;
      }
      info = fresh;
      if (!fresh.spritesheetUnchanged) {
        final bytes = fresh.decodedBytes();
        if (bytes != null) {
          sheetBytes = bytes;
          final slug = fresh.slug ?? '';
          final revision = fresh.spritesheetRevision ?? '';
          if (slug.isNotEmpty && revision.isNotEmpty) {
            unawaited(
              PetSpriteCache.writeSheet(connectionId, slug, revision, bytes),
            );
            unawaited(PetSpriteCache.pruneSheets(connectionId));
          }
        }
      }
      usingCache = false;
      error = null;
      unawaited(_json.write('info', fresh.toJson()));
      unawaited(_json.write('meta', fresh.meta.toJson()));
    } on PetsUnsupportedException catch (e) {
      if (token != _sheetToken) return;
      supported = false;
      error = e;
    } catch (e) {
      if (token != _sheetToken) return;
      error = e;
    } finally {
      if (token == _sheetToken) {
        sheetLoading = false;
        if (!_closed) notifyListeners();
      }
    }
  }

  Future<void> loadGallery() {
    final existing = _galleryLoading;
    if (existing != null) return existing;
    final future = _loadGallery().whenComplete(() => _galleryLoading = null);
    _galleryLoading = future;
    return future;
  }

  /// Installed pets only: this is the fast path that makes the page usable
  /// without waiting for the petdex manifest. The full catalog follows in the
  /// background so search can still see the whole gallery.
  Future<void> _loadGallery() async {
    if (_closed) return;
    galleryLoading = true;
    notifyListeners();
    try {
      final fresh = await client
          .gallery(localOnly: true)
          .timeout(const Duration(seconds: 10));
      if (_closed) return;
      gallery = _mergeGallery(fresh);
      unawaited(_json.write('gallery', gallery!.toJson()));
      error = null;
    } catch (_) {
      // Keep the cached gallery; a picker that opens offline still works.
      _ensureActiveGallery();
      unawaited(_loadConfiguredPet());
    } finally {
      galleryLoading = false;
      if (!_closed) notifyListeners();
    }
    unawaited(_loadCatalog());
  }

  Future<void> _loadCatalog() {
    final existing = _catalogLoading;
    if (existing != null) return existing;
    final future = _loadCatalogBody().whenComplete(
      () => _catalogLoading = null,
    );
    _catalogLoading = future;
    return future;
  }

  Future<void> _loadCatalogBody() async {
    if (_closed) return;
    try {
      final fresh = await client.gallery().timeout(_catalogTimeout);
      if (_closed) return;
      gallery = _mergeGallery(fresh);
      unawaited(_json.write('gallery', gallery!.toJson()));
      notifyListeners();
    } catch (_) {
      // The installed-only gallery is already on screen; a slow or offline
      // manifest simply leaves it there.
    }
  }

  /// Adds the active pet to a gallery payload even when the gateway could not
  /// fetch the manifest, and keeps locally installed pets the payload omitted.
  HermesPetGallery _mergeGallery(HermesPetGallery fresh) {
    final merged = <String, HermesPetGalleryEntry>{
      for (final entry in fresh.pets) entry.slug: entry,
    };
    final current = gallery;
    if (current != null) {
      for (final entry in current.pets) {
        if (entry.installed && !merged.containsKey(entry.slug)) {
          merged[entry.slug] = entry;
        }
      }
    }
    final active = fresh.active.isNotEmpty ? fresh.active : _activeSlug();
    if (active.isNotEmpty && !merged.containsKey(active)) {
      merged[active] = HermesPetGalleryEntry(
        slug: active,
        displayName: _displayNameFor(active) ?? active,
        installed: true,
      );
    }
    return HermesPetGallery(
      enabled: fresh.enabled,
      active: active,
      pets: List.unmodifiable(merged.values),
    );
  }

  HermesPetGallery? _withInstalled(HermesPetGallery? current, String slug) {
    final base =
        current ?? const HermesPetGallery(enabled: true, active: '', pets: []);
    final pets = <HermesPetGalleryEntry>[];
    var found = false;
    for (final entry in base.pets) {
      if (entry.slug != slug) {
        pets.add(entry);
        continue;
      }
      found = true;
      pets.add(
        entry.installed
            ? entry
            : HermesPetGalleryEntry(
                slug: entry.slug,
                displayName: entry.displayName,
                installed: true,
                spritesheetUrl: entry.spritesheetUrl,
                curated: entry.curated,
                generated: entry.generated,
              ),
      );
    }
    if (!found) {
      pets.insert(
        0,
        HermesPetGalleryEntry(
          slug: slug,
          displayName: _displayNameFor(slug) ?? slug,
          installed: true,
        ),
      );
    }
    return HermesPetGallery(
      enabled: true,
      active: slug,
      pets: List.unmodifiable(pets),
    );
  }

  void _ensureActiveGallery() {
    gallery = _mergeGallery(
      gallery ?? const HermesPetGallery(enabled: false, active: '', pets: []),
    );
  }

  String _activeSlug() {
    for (final value in [meta?.slug, info?.slug, gallery?.active]) {
      if (value != null && value.isNotEmpty) return value;
    }
    return '';
  }

  String? _displayNameFor(String slug) {
    if (meta?.slug == slug) return meta?.displayName;
    if (info?.slug == slug) return info?.displayName;
    for (final entry in gallery?.pets ?? const <HermesPetGalleryEntry>[]) {
      if (entry.slug == slug) return entry.displayName;
    }
    return null;
  }

  String get _favouritesKey => 'ng-pets.$connectionId.favourites';

  bool isFavourite(String slug) => favourites.contains(slug);

  /// Pins/unpins a pet locally and persists it for the next launch. Purely a
  /// picker convenience, so it never waits on the gateway.
  Future<void> toggleFavourite(String slug) async {
    if (slug.isEmpty) return;
    if (!favourites.remove(slug)) favourites.add(slug);
    notifyListeners();
    try {
      await _prefs.setStringList(_favouritesKey, favourites.toList()..sort());
    } catch (_) {
      // A failed write only loses the pin on the next launch.
    }
  }

  /// `config.get full` is cheap and, unlike `pet.gallery`, still names the
  /// configured slug while the pet is disabled. It lets the page show the
  /// default gateway pet even when the gallery RPC is slow or unavailable.
  Future<void> _loadConfiguredPet() async {
    if (_closed) return;
    try {
      final result = await gateway.call('config.get', const {'key': 'full'});
      if (_closed) return;
      final config = result['config'];
      final display = config is Map ? config['display'] : null;
      final pet = display is Map ? display['pet'] : null;
      if (pet is! Map) return;
      final rawSlug = pet['slug'];
      if (rawSlug is! String || rawSlug.trim().isEmpty) return;
      final slug = rawSlug.trim();
      // A real gallery already knows better; only seed an empty one.
      if (gallery != null && gallery!.pets.isNotEmpty) return;
      final configured = HermesPetGallery(
        enabled: pet['enabled'] == true,
        active: slug,
        pets: [
          HermesPetGalleryEntry(
            slug: slug,
            displayName: _displayNameFor(slug) ?? meta?.displayName ?? slug,
            installed: true,
          ),
        ],
      );
      gallery = _mergeGallery(configured);
      unawaited(_json.write('gallery', gallery!.toJson()));
      notifyListeners();
    } catch (_) {
      // Older gateways may not expose config.get; the gallery still works.
    }
  }

  Uint8List? thumbFor(HermesPetGalleryEntry entry) => thumbs[entry.slug];

  void loadThumb(HermesPetGalleryEntry entry) {
    if (thumbs.containsKey(entry.slug) ||
        _thumbInFlight.contains(entry.slug) ||
        _thumbQueued.contains(entry.slug) ||
        _closed) {
      return;
    }
    _thumbQueued.add(entry.slug);
    // Installed sheets are already on disk server-side and are the ones the
    // user is most likely to adopt; remote previews can hit the network.
    if (entry.installed) {
      _thumbQueue.insert(0, entry);
    } else {
      _thumbQueue.add(entry);
    }
    _drainThumbs();
  }

  void _drainThumbs() {
    // Previews are themselves long-handler RPCs; do not compete with an
    // in-flight adopt/remove that the user is waiting on.
    if (_mutating > 0) return;
    while (!_closed &&
        _thumbInFlight.length < _maxThumbRequests &&
        _thumbQueue.isNotEmpty) {
      final entry = _thumbQueue.removeAt(0);
      if (thumbs.containsKey(entry.slug) ||
          _thumbInFlight.contains(entry.slug)) {
        _thumbQueued.remove(entry.slug);
        continue;
      }
      _thumbQueued.remove(entry.slug);
      _thumbInFlight.add(entry.slug);
      unawaited(_loadThumb(entry));
    }
  }

  Future<void> _loadThumb(HermesPetGalleryEntry entry) async {
    try {
      var bytes = await PetSpriteCache.readThumb(connectionId, entry.slug);
      if (bytes == null && !_closed) {
        final uri = await client.thumb(
          entry.slug,
          spritesheetUrl: entry.spritesheetUrl.isEmpty
              ? null
              : entry.spritesheetUrl,
        );
        if (uri != null) {
          bytes = _decodeDataUri(uri);
          if (bytes != null) {
            await PetSpriteCache.writeThumb(connectionId, entry.slug, bytes);
          }
        }
      }
      if (!_closed && bytes != null) {
        thumbs[entry.slug] = bytes;
        notifyListeners();
      }
    } catch (_) {
      // A missing preview never blocks adopting a pet.
    } finally {
      _thumbInFlight.remove(entry.slug);
      _drainThumbs();
    }
  }

  static Uint8List? _decodeDataUri(String uri) {
    final comma = uri.indexOf(',');
    if (comma < 0 || !uri.startsWith('data:image/')) return null;
    try {
      final decoded = base64.decode(uri.substring(comma + 1));
      return decoded.isEmpty ? null : Uint8List.fromList(decoded);
    } catch (_) {
      return null;
    }
  }

  /// Adopt/install: patch the picker immediately, then confirm with the
  /// gateway. `pet.select` can download a pet, so waiting on it before showing
  /// the active state made the button feel broken.
  Future<void> adopt(String slug) async {
    if (slug.isEmpty) return;
    final previousMeta = meta;
    final previousInfo = info;
    final previousBytes = sheetBytes;
    final previousGallery = gallery;
    _mutating++;
    meta = HermesPetMeta(
      enabled: true,
      slug: slug,
      displayName: _displayNameFor(slug) ?? meta?.displayName ?? slug,
      scale: meta?.scale ?? info?.scale,
      spritesheetRevision: meta?.spritesheetRevision,
    );
    if (info?.slug != slug) {
      info = null;
      sheetBytes = null;
      usingCache = false;
    }
    gallery = _withInstalled(previousGallery, slug);
    notifyListeners();
    try {
      await client.select(slug);
      if (_closed) return;
      // A newly installed pet has a new sheet; fetch it in the background.
      _sheetLoading = null;
      _sheetToken++;
      unawaited(refreshSheet());
      _scheduleRefresh();
    } catch (e) {
      if (_isUnknownOutcome(e)) {
        // The gateway keeps installing after our client deadline, and a
        // stalled gateway can close the socket mid-install. Keep the
        // optimistic pick, then retry once the connection is back so a
        // dropped socket does not silently cancel the adopt.
        _scheduleReconcile(const Duration(seconds: 20));
        unawaited(_retrySelect(slug));
        return;
      }
      meta = previousMeta;
      info = previousInfo;
      sheetBytes = previousBytes;
      gallery = previousGallery;
      notifyListeners();
      rethrow;
    } finally {
      _mutating--;
      _drainThumbs();
    }
  }

  Future<void> hide() async {
    final previousMeta = meta;
    final previousGallery = gallery;
    _mutating++;
    meta = HermesPetMeta(
      enabled: false,
      slug: _activeSlug(),
      displayName: meta?.displayName ?? info?.displayName,
      scale: meta?.scale ?? info?.scale,
      spritesheetRevision:
          meta?.spritesheetRevision ?? info?.spritesheetRevision,
    );
    gallery = gallery == null
        ? null
        : HermesPetGallery(
            enabled: false,
            active: gallery!.active,
            pets: gallery!.pets,
          );
    notifyListeners();
    try {
      await client.disable();
      if (_closed) return;
      _scheduleRefresh();
    } catch (e) {
      if (_isUnknownOutcome(e)) {
        _scheduleReconcile(const Duration(seconds: 20));
        return;
      }
      meta = previousMeta;
      gallery = previousGallery;
      notifyListeners();
      rethrow;
    } finally {
      _mutating--;
      _drainThumbs();
    }
  }

  Future<void> remove(String slug) async {
    final previousMeta = meta;
    final previousInfo = info;
    final previousBytes = sheetBytes;
    final previousGallery = gallery;
    final wasActive = _activeSlug() == slug;
    _mutating++;
    if (gallery != null) {
      gallery = HermesPetGallery(
        enabled: wasActive ? false : gallery!.enabled,
        active: wasActive ? '' : gallery!.active,
        pets: List.unmodifiable([
          for (final entry in gallery!.pets)
            if (entry.slug != slug) entry,
        ]),
      );
    }
    if (wasActive) {
      meta = HermesPetMeta(
        enabled: false,
        slug: null,
        displayName: meta?.displayName,
        scale: meta?.scale ?? info?.scale,
        spritesheetRevision:
            meta?.spritesheetRevision ?? info?.spritesheetRevision,
      );
      info = null;
      sheetBytes = null;
      usingCache = false;
    }
    notifyListeners();
    try {
      await client.remove(slug);
      if (_closed) return;
      _scheduleRefresh();
    } catch (e) {
      if (_isUnknownOutcome(e)) {
        _scheduleReconcile(const Duration(seconds: 20));
        return;
      }
      meta = previousMeta;
      info = previousInfo;
      sheetBytes = previousBytes;
      gallery = previousGallery;
      notifyListeners();
      rethrow;
    } finally {
      _mutating--;
      _drainThumbs();
    }
  }

  Future<void> setScale(double value) async {
    final previousMeta = meta ?? info?.meta;
    _applyMeta(
      HermesPetMeta(
        enabled: meta?.enabled ?? info?.enabled ?? false,
        slug: meta?.slug ?? info?.slug,
        displayName: meta?.displayName ?? info?.displayName,
        scale: value,
        spritesheetRevision:
            meta?.spritesheetRevision ?? info?.spritesheetRevision,
      ),
    );
    notifyListeners();
    try {
      final applied = await client.scale(value);
      if (_closed) return;
      final live = meta;
      if (live != null && live.scale != applied) {
        _applyMeta(
          HermesPetMeta(
            enabled: live.enabled,
            slug: live.slug,
            displayName: live.displayName,
            scale: applied,
            spritesheetRevision: live.spritesheetRevision,
          ),
        );
        notifyListeners();
      }
      unawaited(refreshSheet(knownRevision: info?.spritesheetRevision));
    } catch (e) {
      if (previousMeta != null) _applyMeta(previousMeta);
      notifyListeners();
      rethrow;
    }
  }

  /// Re-reads the active pet after an explicit refresh. The gallery is kept:
  /// mutations patch it locally instead of re-pulling the network manifest.
  Future<void> reload() async {
    error = null;
    _loadToken++;
    _loading = null;
    await load();
  }

  void _onEvent(StreamEvent event) {
    if (event.type == 'pet.changed') {
      // Mutations already patched local state; reconcile once afterwards
      // instead of letting a burst of `pet.changed` frames reload in a loop.
      if (_mutating > 0) return;
      final changed = HermesPetMeta.fromJson(event.data);
      if (changed.spritesheetRevision != meta?.spritesheetRevision ||
          changed.enabled != meta?.enabled ||
          changed.slug != meta?.slug) {
        _scheduleRefresh();
      }
      return;
    }
    switch (event.type) {
      case 'tool.start':
      case 'tool.generating':
      case 'message.delta':
        _setState(HermesPetState.run);
        break;
      case 'tool.complete':
        _setState(
          event.data['error'] != null || event.data['ok'] == false
              ? HermesPetState.failed
              : HermesPetState.review,
        );
        break;
      case 'message.complete':
        _setState(HermesPetState.wave);
        break;
      default:
        break;
    }
  }

  void _scheduleRefresh() {
    _eventTimer?.cancel();
    _eventTimer = Timer(const Duration(milliseconds: 200), () {
      unawaited(_refreshActive());
    });
  }

  /// One delayed probe after a mutation we stopped waiting for. The gateway
  /// may still be finishing the same work, so do not reconcile immediately.
  void _scheduleReconcile(Duration delay) {
    _reconcileTimer?.cancel();
    _reconcileTimer = Timer(delay, () {
      if (!_closed) unawaited(_refreshActive());
    });
  }

  /// A mutation whose answer never arrived. The gateway may still be working
  /// (installing a pet can outlive our deadline) and a stalled event loop can
  /// drop the socket under us, so the outcome is unknown, not a failure.
  static bool _isUnknownOutcome(Object error) {
    if (error is! JsonRpcError) return false;
    if (error.reason == 'connection_closed') return true;
    final message = error.message.toLowerCase();
    return message.contains('timeout') || message.contains('connection closed');
  }

  /// Re-sends an adopt after a reconnect. `pet.select` is idempotent, so this
  /// is safe even when the first attempt finished server-side.
  Future<void> _retrySelect(String slug) async {
    _mutating++;
    try {
      await gateway.connected(timeout: const Duration(seconds: 20));
      if (_closed) return;
      await client.select(slug);
      if (_closed) return;
      _sheetLoading = null;
      _sheetToken++;
      unawaited(refreshSheet());
      _scheduleRefresh();
    } catch (_) {
      // The delayed reconcile probe still settles the real state.
    } finally {
      _mutating--;
      _drainThumbs();
    }
  }

  Future<void> _refreshActive() async {
    if (_closed) return;
    try {
      final live = await client.meta();
      if (_closed) return;
      final changed =
          live.spritesheetRevision != meta?.spritesheetRevision ||
          live.enabled != meta?.enabled ||
          live.slug != meta?.slug;
      _applyMeta(live);
      _ensureActiveGallery();
      if (live.enabled && live.slug != null && live.slug!.isNotEmpty) {
        if (changed || sheetBytes == null) unawaited(refreshSheet());
      } else {
        info = null;
        sheetBytes = null;
        usingCache = false;
      }
      notifyListeners();
    } catch (_) {
      // Keep the optimistic state; the next load or event will retry.
    }
  }

  /// The same 8 → 1 activity mapping the CLI and desktop use, fenced by a
  /// short idle timer so a finished turn does not leave the pet stuck.
  void _setState(HermesPetState next) {
    if (state != next) {
      state = next;
      notifyListeners();
    }
    _idleTimer?.cancel();
    if (!enabled) return;
    _idleTimer = Timer(
      next == HermesPetState.failed
          ? const Duration(seconds: 2)
          : const Duration(seconds: 4),
      () {
        if (_closed || state == HermesPetState.waiting) return;
        state = HermesPetState.idle;
        notifyListeners();
      },
    );
  }

  Future<Map<String, dynamic>> _call(
    String method,
    Map<String, dynamic> params,
  ) async {
    if (_closed) throw StateError('Pets scope is no longer selected');
    await gateway.connected();
    if (_closed) throw StateError('Pets scope is no longer selected');
    try {
      final timeout = _methodTimeouts[method] ?? const Duration(seconds: 30);
      return {'result': await gateway.call(method, params, timeout: timeout)};
    } on JsonRpcError catch (e) {
      return {
        'error': {'code': e.code, 'message': e.message, 'data': e.data},
      };
    }
  }

  @override
  void dispose() {
    _closed = true;
    _idleTimer?.cancel();
    _eventTimer?.cancel();
    _reconcileTimer?.cancel();
    _eventSub?.cancel();
    _requestSub?.cancel();
    super.dispose();
  }
}
