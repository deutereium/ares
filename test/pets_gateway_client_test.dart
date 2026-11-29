import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/hermes_pet.dart';
import 'package:hermes_android/core/services/capability_registry.dart';
import 'package:hermes_android/core/services/pets_gateway_client.dart';
import 'package:hermes_android/core/services/ws_client.dart';

class _RecordingRpc {
  final List<({String method, Map<String, dynamic> params})> calls = [];
  final List<Map<String, dynamic>> responses;

  _RecordingRpc(this.responses);

  Future<Map<String, dynamic>> call(
    String method,
    Map<String, dynamic> params,
  ) async {
    calls.add((method: method, params: params));
    if (responses.isEmpty) {
      throw StateError('no canned response for $method');
    }
    return responses.removeAt(0);
  }
}

Map<String, dynamic> _ok(Map<String, dynamic> result) => {
  'jsonrpc': '2.0',
  'id': 1,
  'result': result,
};

Map<String, dynamic> _error(int code, String message) => {
  'jsonrpc': '2.0',
  'id': 1,
  'error': {'code': code, 'message': message},
};

final String _sheetBase64 = base64.encode(Uint8List.fromList([1, 2, 3, 4]));

Map<String, dynamic> _infoJson({bool withSheet = true}) => {
  'enabled': true,
  'slug': 'boba',
  'displayName': 'Boba',
  'mime': 'image/png',
  if (withSheet) 'spritesheetBase64': _sheetBase64,
  'spritesheetRevision': 'rev-1',
  'frameW': 192,
  'frameH': 208,
  'framesPerState': 6,
  'framesByState': {'idle': 4},
  'framesByRow': {'idle': 4, 'waving': 5},
  'loopMs': 1100,
  'scale': 0.5,
  'stateRows': [
    'idle',
    'running-right',
    'running-left',
    'waving',
    'jumping',
    'failed',
    'waiting',
    'running',
    'review',
  ],
};

void main() {
  group('HermesPetInfo', () {
    test('parses gateway spritesheet geometry and decodes bytes', () {
      final info = HermesPetInfo.fromJson(_infoJson());

      expect(info.enabled, isTrue);
      expect(info.slug, 'boba');
      expect(info.frameWidth, 192);
      expect(info.frameHeight, 208);
      expect(info.scale, 0.5);
      expect(info.decodedBytes(), hasLength(4));
    });

    test('resolves row aliases from both sheet taxonomies', () {
      final info = HermesPetInfo.fromJson(_infoJson());
      expect(info.rowIndexFor(HermesPetState.wave), 3);
      expect(info.rowIndexFor(HermesPetState.jump), 4);
      expect(info.rowIndexFor(HermesPetState.waiting), 6);
      expect(info.frameCountFor(HermesPetState.wave), 5);
      expect(info.frameCountFor(HermesPetState.failed), 6);

      final legacy = HermesPetInfo.fromJson(
        _infoJson()
          ..['stateRows'] = [
            'idle',
            'wave',
            'run',
            'failed',
            'review',
            'jump',
            'extra1',
            'extra2',
          ],
      );
      expect(legacy.rowIndexFor(HermesPetState.wave), 1);
    });

    test('tolerates absent or malformed geometry', () {
      final info = HermesPetInfo.fromJson({'enabled': false, 'frameW': 'oops'});
      expect(info.enabled, isFalse);
      expect(info.frameWidth, HermesPetInfo.defaultFrameWidth);
      expect(info.decodedBytes(), isNull);
      expect(info.rowIndexFor(HermesPetState.idle), 0);
    });
  });

  group('PetsGatewayClient', () {
    test('sends knownRevision for send-once spritesheet bytes', () async {
      final rpc = _RecordingRpc([
        _ok({'enabled': true, 'slug': 'boba', 'spritesheetRevision': 'rev-1'}),
        _ok(_infoJson(withSheet: false)..['spritesheetUnchanged'] = true),
      ]);
      final client = PetsGatewayClient(rpc.call);

      expect(await client.isSupported(), isTrue);
      final info = await client.info(knownRevision: 'rev-1');

      expect(rpc.calls[1].params['knownRevision'], 'rev-1');
      expect(info.spritesheetUnchanged, isTrue);
      expect(info.decodedBytes(), isNull);
    });

    test('an unknown method on the probe disowns the whole family', () async {
      final registry = CapabilityRegistry();
      final rpc = _RecordingRpc([_error(-32601, 'Method not found')]);
      final client = PetsGatewayClient(rpc.call, capabilities: registry);

      expect(await client.isSupported(), isFalse);
      expect(client.cachedSupport, isFalse);
      expect(registry.isUnsupported('pet.info.meta'), isTrue);
      expect(rpc.calls, hasLength(1));
    });

    test('a domain error still proves the family exists', () async {
      final registry = CapabilityRegistry();
      final rpc = _RecordingRpc([
        _ok({'enabled': true}),
        _error(5031, 'pet.select failed'),
      ]);
      final client = PetsGatewayClient(rpc.call, capabilities: registry);

      await client.meta();
      await expectLater(client.select('boba'), throwsA(isA<JsonRpcError>()));
      expect(registry.isSupported('pet.select'), isTrue);
    });

    test('parses the gallery payload', () async {
      final rpc = _RecordingRpc([
        _ok({
          'enabled': true,
          'active': 'boba',
          'pets': [
            {
              'slug': 'boba',
              'displayName': 'Boba',
              'installed': true,
              'spritesheetUrl': '',
            },
          ],
        }),
      ]);
      final gallery = await PetsGatewayClient(rpc.call).gallery();

      expect(gallery.pets, hasLength(1));
      expect(gallery.active, 'boba');
      expect(gallery.pets.single.installed, isTrue);
    });

    test('localOnly skips the remote manifest on the gateway', () async {
      final rpc = _RecordingRpc([
        _ok({'enabled': true, 'active': '', 'pets': []}),
      ]);
      await PetsGatewayClient(rpc.call).gallery(localOnly: true);

      expect(rpc.calls.single.method, 'pet.gallery');
      expect(rpc.calls.single.params['localOnly'], isTrue);
    });
  });
}
