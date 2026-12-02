import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/ws_client.dart';
import 'package:hermes_android/nextgen/data/chat_controller.dart';
import 'package:hermes_android/nextgen/data/ng_pets.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/chat_pet.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/canonical_replay_fixture.dart';

class _OverlayGateway extends NextGenGateway {
  _OverlayGateway() : super(fixtureConnection());

  final Map<String, Map<String, dynamic>> results = {};

  @override
  Future<WsClient> connected({
    Duration timeout = const Duration(seconds: 20),
  }) async => WsClient('http://127.0.0.1:1');

  @override
  Future<Map<String, dynamic>> call(
    String method,
    Map<String, dynamic> params, {
    Duration timeout = const Duration(seconds: 30),
  }) async => results[method] ?? <String, dynamic>{};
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

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('the chat pet floats, reports work and accepts a petting', (
    tester,
  ) async {
    final gateway = _OverlayGateway()
      ..results.addAll({'pet.info.meta': _meta(), 'pet.info': _info()});
    final prefs = await SharedPreferences.getInstance();
    final pets = NgPets(gateway, prefs);
    final chat = NgChatController(gateway)
      ..running = true
      ..status = 'Reading files';
    addTearDown(() {
      chat.dispose();
      pets.dispose();
      gateway.dispose();
    });

    await pets.load();
    await pets.refreshSheet();
    expect(pets.hasSprite, isTrue);

    await tester.pumpWidget(
      MaterialApp(
        theme: nextGenTheme(Brightness.light, NextGenLook.instance),
        home: Scaffold(
          body: Stack(
            children: [
              NgChatPetOverlay(chat: chat, pets: pets, bottomInset: 120),
            ],
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const ValueKey('ng-chat-pet')), findsOneWidget);
    expect(find.text('Reading files'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('ng-chat-pet')));
    await tester.pump();
    expect(find.byKey(const ValueKey('ng-chat-pet-hearts-1')), findsOneWidget);

    await tester.drag(
      find.byKey(const ValueKey('ng-chat-pet')),
      const Offset(40, -30),
    );
    await tester.pump();
    expect(pets.prefsPosition(), isNotNull);

    // The pet may roam below the composer instead of stopping at its top.
    await tester.drag(
      find.byKey(const ValueKey('ng-chat-pet')),
      const Offset(0, 400),
    );
    await tester.pump();
    expect(pets.prefsPosition()!.dy, greaterThan(380));

    await tester.pump(const Duration(seconds: 2));
  });
}
