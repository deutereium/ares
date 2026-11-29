// One Pets authority per NextGen gateway: gateway RPC, a revision-checked disk
// cache for the (multi-MB) spritesheet, and the activity → animation mapping.
//
// The gateway owns the pet and its config; this controller never invents a pet
// locally. Cache reads are shown immediately so opening Pets stays fast even
// when the gateway has to build or fetch a sheet.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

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
  NgPets(this.gateway, SharedPreferences preferences) {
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
    client = PetsGatewayClient(_call);
    _eventSub = gateway.events.listen(_onEvent);
    _requestSub = gateway.serverRequests.listen((_) => _setState(HermesPetState.waiting));
  }

  final NextGenGateway gateway;
  late final String connectionId;
  late final NgJsonCache _json;
  late final PetsGatewayClient client;

  StreamSubscription<StreamEvent>? _eventSub;
  StreamSubscription<NgServerRequest>? _requestSub;
  Timer? _idleTimer;
  bool _closed = false;
  Future<void>? _loading;
  Future<void>? _sheetLoading;
  Future<void>? _galleryLoading;
  final Set<String> _thumbInFlight = {};

  bool supported = false;
  bool loading = false;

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

  /// Cheap first load: cached metadata paints immediately, then a metadata
  /// probe decides whether the cached sheet is still current.
  Future<void> load() =>
      _loading ??= _load().whenComplete(() => _loading = null);

  Future<void> _load() async {
    if (_closed) return;
    loading = true;
    _hydrate();
    notifyListeners();
    try {
      final live = await client.meta();
      if (_closed) return;
      _applyMeta(live);
      supported = true;
      error = null;
      await _json.write('meta', live.toJson());

      if (!live.enabled || live.slug == null || live.slug!.isEmpty) {
        info = null;
        sheetBytes = null;
        usingCache = false;
      } else {
        final cached = _readInfo();
        final reusable = cached != null && _sameSheet(cached, live);
        if (reusable && sheetBytes == null) {
          sheetBytes = await PetSpriteCache.readSheet(
            connectionId,
            live.slug!,
            live.spritesheetRevision ?? '',
          );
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
          await refreshSheet();
        }
      }
      unawaited(loadGallery());
    } on PetsUnsupportedException catch (e) {
      supported = false;
      error = e;
    } catch (e) {
      error = e;
    } finally {
      loading = false;
      notifyListeners();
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
  Future<void> refreshSheet({String? knownRevision}) =>
      _sheetLoading ??= _refreshSheet(knownRevision).whenComplete(
            () => _sheetLoading = null,
          );

  Future<void> _refreshSheet(String? knownRevision) async {
    try {
      final fresh = await client.info(knownRevision: knownRevision);
      if (_closed) return;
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
      await _json.write('info', fresh.toJson());
      await _json.write('meta', fresh.meta.toJson());
    } on PetsUnsupportedException catch (e) {
      supported = false;
      error = e;
    } catch (e) {
      error = e;
    } finally {
      notifyListeners();
    }
  }

  Future<void> loadGallery() =>
      _galleryLoading ??= _loadGallery().whenComplete(
            () => _galleryLoading = null,
          );

  Future<void> _loadGallery() async {
    try {
      final fresh = await client.gallery();
      if (_closed) return;
      gallery = fresh;
      await _json.write('gallery', fresh.toJson());
      error = null;
    } catch (_) {
      // Keep the cached gallery; a picker that opens offline still works.
    } finally {
      notifyListeners();
    }
  }

  Uint8List? thumbFor(HermesPetGalleryEntry entry) => thumbs[entry.slug];

  void loadThumb(HermesPetGalleryEntry entry) {
    if (thumbs.containsKey(entry.slug) ||
        _thumbInFlight.contains(entry.slug) ||
        _closed) {
      return;
    }
    _thumbInFlight.add(entry.slug);
    unawaited(() async {
      try {
        var bytes = await PetSpriteCache.readThumb(connectionId, entry.slug);
        if (bytes == null) {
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
      }
    }());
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

  Future<void> adopt(String slug) async {
    await client.select(slug);
    await reload();
  }

  Future<void> hide() async {
    await client.disable();
    await reload();
  }

  Future<void> remove(String slug) async {
    await client.remove(slug);
    await reload();
  }

  Future<void> setScale(double value) async {
    await client.scale(value);
    await refreshSheet(knownRevision: info?.spritesheetRevision);
  }

  /// Re-reads everything after a mutation, bypassing the cached-sheet short
  /// circuit only when the gateway reports a new revision.
  Future<void> reload() async {
    error = null;
    meta = null;
    await load();
  }

  void _onEvent(StreamEvent event) {
    if (event.type == 'pet.changed') {
      final changed = HermesPetMeta.fromJson(event.data);
      if (changed.spritesheetRevision != meta?.spritesheetRevision ||
          changed.enabled != meta?.enabled ||
          changed.slug != meta?.slug) {
        unawaited(reload());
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

  /// The same 8 → 1 activity mapping the CLI and desktop use, fenced by a
  /// short idle timer so a finished turn does not leave the pet stuck.
  void _setState(HermesPetState next) {
    if (state != next) {
      state = next;
      notifyListeners();
    }
    _idleTimer?.cancel();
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
      return {'result': await gateway.call(method, params)};
    } on JsonRpcError catch (e) {
      return {
        'error': {
          'code': e.code,
          'message': e.message,
          'data': e.data,
        },
      };
    }
  }

  @override
  void dispose() {
    _closed = true;
    _idleTimer?.cancel();
    _eventSub?.cancel();
    _requestSub?.cancel();
    super.dispose();
  }
}
