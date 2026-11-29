// Gateway `pet.*` JSON-RPC client. Pets are a cosmetic, server-owned surface:
// the gateway holds the installed sheets and `display.pet.*`, Android only
// renders and drives the picker. The family is served by Hermes' interactive
// sidecar, so a missing method is a compatibility signal, not an error.
import '../models/hermes_pet.dart';
import 'capability_registry.dart';
import 'ws_client.dart';

/// Sends one JSON-RPC call and returns its raw envelope.
///
/// A function type keeps the client usable from the live [WsClient], a
/// recovery socket, or a test double without owning connection state.
typedef PetRpcCall =
    Future<Map<String, dynamic>> Function(
      String method,
      Map<String, dynamic> params,
    );

/// The connected gateway predates the `pet.*` RPC family.
class PetsUnsupportedException implements Exception {
  const PetsUnsupportedException(this.method, this.message);

  final String method;
  final String message;

  @override
  String toString() => 'PetsUnsupportedException($method): $message';
}

class PetsGatewayClient {
  static const int _unknownMethodCode = -32601;

  /// The cheapest method that proves the whole family is reachable.
  static const String _probeMethod = 'pet.info.meta';

  final PetRpcCall _call;

  /// Optional shared registry, so one probe informs the whole app.
  final CapabilityRegistry? capabilities;

  bool? _supported;

  PetsGatewayClient(this._call, {this.capabilities});

  bool? get cachedSupport => _supported;

  /// Support is decided by `pet.info.meta` alone; a missing sibling method
  /// leaves the verdict intact instead of dropping the whole Pets page.
  Future<bool> isSupported() async {
    final known = _supported;
    if (known != null) return known;
    try {
      await meta();
      return true;
    } on PetsUnsupportedException {
      return false;
    }
  }

  Future<HermesPetMeta> meta() async {
    final result = await _request(_probeMethod, const {});
    return HermesPetMeta.fromJson(result);
  }

  /// [knownRevision] enables send-once spritesheet bytes: the gateway omits
  /// `spritesheetBase64` when the caller already holds that revision.
  Future<HermesPetInfo> info({String? knownRevision}) async {
    final params = <String, dynamic>{};
    if (knownRevision != null && knownRevision.isNotEmpty) {
      params['knownRevision'] = knownRevision;
    }
    final result = await _request('pet.info', params);
    return HermesPetInfo.fromJson(result);
  }

  Future<HermesPetGallery> gallery({bool localOnly = false}) async {
    final result = await _request(
      'pet.gallery',
      localOnly ? {'localOnly': true} : const {},
    );
    return HermesPetGallery.fromJson(result);
  }

  Future<void> select(String slug) => _ok('pet.select', {'slug': slug});

  Future<void> remove(String slug) => _ok('pet.remove', {'slug': slug});

  Future<void> rename(String slug, String name) =>
      _ok('pet.rename', {'slug': slug, 'name': name});

  Future<void> disable() => _ok('pet.disable', const {});

  Future<double> scale(double value) async {
    final result = await _request('pet.scale', {'scale': value});
    final scaled = result['scale'];
    return scaled is num ? scaled.toDouble() : value;
  }

  /// Idle-frame PNG data URI for a gallery row, or null when unavailable.
  Future<String?> thumb(String slug, {String? spritesheetUrl}) async {
    final params = <String, dynamic>{'slug': slug};
    if (spritesheetUrl != null && spritesheetUrl.isNotEmpty) {
      params['url'] = spritesheetUrl;
    }
    final result = await _request('pet.thumb', params);
    if (result['ok'] != true) return null;
    final uri = result['dataUri'];
    return uri is String && uri.startsWith('data:image/') ? uri : null;
  }

  Future<void> _ok(String method, Map<String, dynamic> params) async {
    await _request(method, params);
  }

  Future<Map<String, dynamic>> _request(
    String method,
    Map<String, dynamic> params,
  ) async {
    final registry = capabilities;
    if (registry != null && registry.isUnsupported(method)) {
      if (method == _probeMethod) _supported = false;
      throw PetsUnsupportedException(method, 'This gateway has no $method');
    }
    final Map<String, dynamic> response;
    try {
      response = await _call(method, params);
    } catch (error) {
      registry?.recordFailure(method, error);
      rethrow;
    }
    final error = response['error'];
    if (error != null) {
      final rpcError = error is Map
          ? JsonRpcError.fromGateway(
              method,
              error,
              fallbackMessage: 'Gateway pets call failed',
            )
          : JsonRpcError(method, 'Gateway pets call failed');
      registry?.recordFailure(method, rpcError);
      if (_isUnknownMethod(rpcError)) {
        if (method == _probeMethod) _supported = false;
        throw PetsUnsupportedException(method, rpcError.message);
      }
      // A real domain error still proves the RPC family exists.
      _supported = true;
      throw rpcError;
    }
    _supported = true;
    registry?.recordSuccess(method);
    final result = response['result'];
    return result is Map
        ? Map<String, dynamic>.from(result)
        : <String, dynamic>{};
  }

  static bool _isUnknownMethod(JsonRpcError error) {
    if (error.code == _unknownMethodCode) return true;
    final message = error.message.toLowerCase();
    return message.contains('unknown method') ||
        message.contains('method not found');
  }
}
