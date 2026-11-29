import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/hermes_pet.dart';
import 'package:hermes_android/core/services/pets_gateway_client.dart';
import 'package:hermes_android/core/services/ws_client.dart';
import 'package:hermes_android/nextgen/data/ng_pets.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/canonical_replay_fixture.dart';

class _FakePetsGateway extends NextGenGateway {
  _FakePetsGateway() : super(fixtureConnection());

  final List<String> calls = [];
  final Map<String, Map<String, dynamic>> results = {};
  final Set<String> failMethods = {};

  @override
  Future<WsClient> connected({
    Duration timeout = const Duration(seconds: 20),
  }) async =>
      WsClient('http://127.0.0.1:1');

  @override
  Future<Map<String, dynamic>> call(
    String method,
    Map<String, dynamic> params, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    calls.add(method);
    if (failMethods.contains(method)) {
      throw JsonRpcError(method, 'Method not found', code: -32601);
    }
    return results[method] ?? <String, dynamic>{};
  }
}

Map<String, dynamic> _meta() => {
      'enabled': true,
      'slug': 'boba',
      'displayName': 'Boba',
      'scale': 0.5,
      'spritesheetRevision': 'rev-1',
    };

Map<String, dynamic> _info() => {
      ..._meta(),
      'mime': 'image/png',
      'spritesheetBase64': base64.encode(Uint8List.fromList([1, 2, 3])),
      'frameW': 192,
      'frameH': 208,
      'framesPerState': 6,
      'loopMs': 1100,
      'stateRows': ['idle', 'wave', 'run', 'failed', 'review', 'jump'],
    };

Map<String, dynamic> _gallery() => {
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
    };

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('loads a pet through the gateway and exposes its sprite', (
    tester,
  ) async {
    final gateway = _FakePetsGateway()
      ..results.addAll({
        'pet.info.meta': _meta(),
        'pet.info': _info(),
        'pet.gallery': _gallery(),
      });
    final prefs = await SharedPreferences.getInstance();
    final pets = NgPets(gateway, prefs);
    addTearDown(() {
      pets.dispose();
      gateway.dispose();
    });

    await pets.load();
    await tester.pumpAndSettle();

    expect(pets.supported, isTrue);
    expect(pets.error, isNull);
    expect(pets.hasSprite, isTrue);
    expect(pets.info!.scale, 0.5);
    expect(pets.gallery!.pets.single.slug, 'boba');
    expect(gateway.calls, contains('pet.info.meta'));
    expect(gateway.calls, contains('pet.info'));
    expect(gateway.calls, contains('pet.gallery'));
  });

  testWidgets('an unavailable family leaves a calm compatibility state', (
    tester,
  ) async {
    final gateway = _FakePetsGateway()..failMethods.add('pet.info.meta');
    final prefs = await SharedPreferences.getInstance();
    final pets = NgPets(gateway, prefs);
    addTearDown(() {
      pets.dispose();
      gateway.dispose();
    });

    await pets.load();
    await tester.pumpAndSettle();

    expect(pets.supported, isFalse);
    expect(pets.error, isA<PetsUnsupportedException>());
    expect(gateway.calls, isNot(contains('pet.info')));
  });

  testWidgets('activity events drive the animation state', (tester) async {
    final gateway = _FakePetsGateway()
      ..results.addAll({
        'pet.info.meta': _meta(),
        'pet.info': _info(),
        'pet.gallery': _gallery(),
      });
    final prefs = await SharedPreferences.getInstance();
    final pets = NgPets(gateway, prefs);
    addTearDown(() {
      pets.dispose();
      gateway.dispose();
    });
    await pets.load();

    gateway.debugEmit(
      StreamEvent(type: 'tool.start', data: const {'name': 'read_file'}),
    );
    // Gateway events fan out through an async broadcast controller.
    await tester.pump();
    expect(pets.state, HermesPetState.run);
    gateway.debugEmit(
      StreamEvent(type: 'message.complete', data: const {}),
    );
    await tester.pump();
    expect(pets.state, HermesPetState.wave);
    // The idle window drains the state back to idle and leaves no timer
    // pending when the widget tree is torn down.
    await tester.pump(const Duration(seconds: 5));
    expect(pets.state, HermesPetState.idle);
  });

  testWidgets('adopting a pet re-reads the gateway state', (tester) async {
    final gateway = _FakePetsGateway()
      ..results.addAll({
        'pet.info.meta': _meta(),
        'pet.info': _info(),
        'pet.gallery': _gallery(),
        'pet.select': {'ok': true, 'slug': 'boba'},
      });
    final prefs = await SharedPreferences.getInstance();
    final pets = NgPets(gateway, prefs);
    addTearDown(() {
      pets.dispose();
      gateway.dispose();
    });
    await pets.load();

    await pets.adopt('boba');
    await tester.pumpAndSettle();

    expect(gateway.calls, contains('pet.select'));
    expect(
      gateway.calls.where((method) => method == 'pet.info.meta').length,
      greaterThanOrEqualTo(2),
    );
  });
}
