import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/hermes_pet.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/pets_gateway_client.dart';
import 'package:hermes_android/core/services/ws_client.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/data/ng_pets.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/nextgen_l10n.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/nextgen_scope.dart';
import 'package:hermes_android/nextgen/ui/pets_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/canonical_replay_fixture.dart';

class _FakePetsGateway extends NextGenGateway {
  _FakePetsGateway() : super(fixtureConnection());

  final List<String> calls = [];
  final List<({String method, Map<String, dynamic> params})> invocations = [];
  final Map<String, Map<String, dynamic>> results = {};
  final Map<String, Completer<void>> gates = {};
  final Set<String> failMethods = {};
  final Set<String> timeoutMethods = {};
  final Set<String> connectionClosedMethods = {};

  @override
  Future<WsClient> connected({
    Duration timeout = const Duration(seconds: 20),
  }) async => WsClient('http://127.0.0.1:1');

  @override
  Future<Map<String, dynamic>> call(
    String method,
    Map<String, dynamic> params, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    calls.add(method);
    invocations.add((
      method: method,
      params: Map<String, dynamic>.from(params),
    ));
    final gate = gates[method];
    if (gate != null) await gate.future;
    if (timeoutMethods.contains(method)) {
      throw JsonRpcError(method, 'Timeout');
    }
    if (connectionClosedMethods.remove(method)) {
      throw JsonRpcError(
        method,
        'Desktop gateway connection closed',
        reason: 'connection_closed',
      );
    }
    if (failMethods.contains(method)) {
      throw JsonRpcError(method, 'Method not found', code: -32601);
    }
    if (method == 'pet.gallery' && params['localOnly'] == true) {
      return results['pet.gallery.local'] ??
          results[method] ??
          <String, dynamic>{};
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
    {
      'slug': 'snow-dragon',
      'displayName': 'Snow Dragon',
      'installed': false,
      'spritesheetUrl': 'https://petdex.example/snow-dragon.webp',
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
        'pet.gallery.local': _gallery(),
      });
    final prefs = await SharedPreferences.getInstance();
    final pets = NgPets(gateway, prefs);
    addTearDown(() {
      pets.dispose();
      gateway.dispose();
    });

    await pets.load();
    await pets.refreshSheet();
    await pets.loadGallery();
    await tester.pumpAndSettle();

    expect(pets.supported, isTrue);
    expect(pets.error, isNull);
    expect(pets.hasSprite, isTrue);
    expect(pets.info!.scale, 0.5);
    expect(pets.gallery!.pets.first.slug, 'boba');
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
        'pet.gallery.local': _gallery(),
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
    gateway.debugEmit(StreamEvent(type: 'message.complete', data: const {}));
    await tester.pump();
    expect(pets.state, HermesPetState.wave);
    // The idle window drains the state back to idle and leaves no timer
    // pending when the widget tree is torn down.
    await tester.pump(const Duration(seconds: 5));
    expect(pets.state, HermesPetState.idle);
  });

  testWidgets('the gallery uses the local-only fast path', (tester) async {
    final gateway = _FakePetsGateway()
      ..results.addAll({
        'pet.info.meta': {'enabled': false},
        'pet.gallery.local': {
          'enabled': false,
          'active': 'snow-dragon',
          'pets': [
            {
              'slug': 'snow-dragon',
              'displayName': 'Snow Dragon',
              'installed': true,
              'spritesheetUrl': '',
            },
          ],
        },
        // The manifest fetch may be slow or return nothing; the local pet must
        // survive either way.
        'pet.gallery': {'enabled': false, 'active': '', 'pets': []},
      });
    final prefs = await SharedPreferences.getInstance();
    final pets = NgPets(gateway, prefs);
    addTearDown(() {
      pets.dispose();
      gateway.dispose();
    });

    await pets.load();
    await pets.loadGallery();
    await tester.pump();

    expect(
      gateway.invocations.any(
        (call) =>
            call.method == 'pet.gallery' && call.params['localOnly'] == true,
      ),
      isTrue,
    );
    expect(pets.gallery!.active, 'snow-dragon');
    expect(pets.gallery!.pets.map((pet) => pet.slug), contains('snow-dragon'));
  });

  testWidgets('adopting a pet updates the picker before the gateway answers', (
    tester,
  ) async {
    final gateway = _FakePetsGateway()
      ..results.addAll({
        'pet.info.meta': _meta(),
        'pet.info': _info(),
        'pet.gallery.local': _gallery(),
        'pet.select': {'ok': true, 'slug': 'snow-dragon'},
      });
    final gate = Completer<void>();
    gateway.gates['pet.select'] = gate;
    final prefs = await SharedPreferences.getInstance();
    final pets = NgPets(gateway, prefs);
    addTearDown(() {
      pets.dispose();
      gateway.dispose();
    });
    await pets.load();
    await pets.loadGallery();

    final adopting = pets.adopt('snow-dragon');
    await tester.pump();

    expect(gateway.calls, contains('pet.select'));
    expect(pets.gallery!.active, 'snow-dragon');
    expect(
      pets.gallery!.pets
          .firstWhere((pet) => pet.slug == 'snow-dragon')
          .installed,
      isTrue,
    );
    expect(pets.enabled, isTrue);

    gate.complete();
    await adopting;
    // Drain the 200ms debounce that reconciles the active pet.
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
  });

  testWidgets('a select timeout keeps the optimistic pick', (tester) async {
    final gateway = _FakePetsGateway()
      ..results.addAll({
        'pet.info.meta': _meta(),
        'pet.info': _info(),
        'pet.gallery.local': _gallery(),
      })
      ..timeoutMethods.add('pet.select');
    final prefs = await SharedPreferences.getInstance();
    final pets = NgPets(gateway, prefs);
    addTearDown(() {
      pets.dispose();
      gateway.dispose();
    });
    await pets.load();
    await pets.loadGallery();

    await pets.adopt('snow-dragon');
    await tester.pump();

    // The gateway may still be installing; the picker keeps the user's choice
    // instead of snapping back on a raw timeout.
    expect(pets.enabled, isTrue);
    expect(pets.gallery!.active, 'snow-dragon');
    expect(
      pets.gallery!.pets
          .firstWhere((pet) => pet.slug == 'snow-dragon')
          .installed,
      isTrue,
    );

    // Drain the delayed reconcile timer so none outlives the test.
    await tester.pump(const Duration(seconds: 21));
    await tester.pumpAndSettle();
  });

  testWidgets('a dropped socket mid-adopt retries after reconnecting', (
    tester,
  ) async {
    final gateway = _FakePetsGateway()
      ..results.addAll({
        'pet.info.meta': _meta(),
        'pet.info': _info(),
        'pet.gallery.local': _gallery(),
      })
      ..connectionClosedMethods.add('pet.select');
    final prefs = await SharedPreferences.getInstance();
    final pets = NgPets(gateway, prefs);
    addTearDown(() {
      pets.dispose();
      gateway.dispose();
    });
    await pets.load();
    await pets.loadGallery();

    await pets.adopt('snow-dragon');
    await tester.pump();

    // A stalled gateway can close the socket mid-install; the pick stays and
    // the adopt is re-sent once the connection is back.
    expect(pets.enabled, isTrue);
    expect(pets.gallery!.active, 'snow-dragon');
    await tester.pump(const Duration(milliseconds: 20));
    expect(gateway.calls.where((method) => method == 'pet.select').length, 2);

    await tester.pump(const Duration(seconds: 21));
    await tester.pumpAndSettle();
  });

  testWidgets('pinning a pet persists across controllers', (tester) async {
    final gateway = _FakePetsGateway()
      ..results.addAll({
        'pet.info.meta': _meta(),
        'pet.info': _info(),
        'pet.gallery.local': _gallery(),
      });
    final prefs = await SharedPreferences.getInstance();
    final pets = NgPets(gateway, prefs);
    await pets.load();
    await pets.loadGallery();

    expect(pets.isFavourite('boba'), isFalse);
    await pets.toggleFavourite('boba');
    expect(pets.isFavourite('boba'), isTrue);

    final restored = NgPets(gateway, prefs);
    addTearDown(() {
      pets.dispose();
      restored.dispose();
      gateway.dispose();
    });
    expect(restored.isFavourite('boba'), isTrue);

    await restored.toggleFavourite('boba');
    expect(restored.isFavourite('boba'), isFalse);
  });

  testWidgets('hiding the pet is optimistic', (tester) async {
    final gateway = _FakePetsGateway()
      ..results.addAll({
        'pet.info.meta': _meta(),
        'pet.info': _info(),
        'pet.gallery.local': _gallery(),
        'pet.disable': {'ok': true},
      });
    final gate = Completer<void>();
    gateway.gates['pet.disable'] = gate;
    final prefs = await SharedPreferences.getInstance();
    final pets = NgPets(gateway, prefs);
    addTearDown(() {
      pets.dispose();
      gateway.dispose();
    });
    await pets.load();
    await pets.refreshSheet();

    final hiding = pets.hide();
    await tester.pump();

    expect(pets.enabled, isFalse);
    expect(pets.hasSprite, isFalse);

    gate.complete();
    await hiding;
    // Drain the 200ms debounce that reconciles the active pet.
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
  });

  testWidgets('removing a pet drops it from the picker immediately', (
    tester,
  ) async {
    final gateway = _FakePetsGateway()
      ..results.addAll({
        'pet.info.meta': _meta(),
        'pet.info': _info(),
        'pet.gallery.local': _gallery(),
        'pet.remove': {'ok': true, 'slug': 'boba'},
      });
    final gate = Completer<void>();
    gateway.gates['pet.remove'] = gate;
    final prefs = await SharedPreferences.getInstance();
    final pets = NgPets(gateway, prefs);
    addTearDown(() {
      pets.dispose();
      gateway.dispose();
    });
    await pets.load();
    await pets.loadGallery();

    final removing = pets.remove('boba');
    await tester.pump();

    expect(pets.gallery!.active, isEmpty);
    expect(pets.gallery!.pets.map((pet) => pet.slug), isNot(contains('boba')));
    expect(pets.enabled, isFalse);

    gate.complete();
    await removing;
    // Drain the 200ms debounce that reconciles the active pet.
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
  });

  testWidgets('the pets page opens on the gateway pet and filters the list', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final gateway = _FakePetsGateway()
      ..results.addAll({
        'pet.info.meta': {'enabled': false},
        'pet.gallery.local': {
          'enabled': false,
          'active': 'snow-dragon',
          'pets': [
            {
              'slug': 'snow-dragon',
              'displayName': 'Snow Dragon',
              'installed': true,
              'spritesheetUrl': '',
            },
            {
              'slug': 'boba',
              'displayName': 'Boba',
              'installed': false,
              'spritesheetUrl': 'https://petdex.example/boba.webp',
            },
          ],
        },
        'pet.gallery': {
          'enabled': false,
          'active': 'snow-dragon',
          'pets': [
            {
              'slug': 'snow-dragon',
              'displayName': 'Snow Dragon',
              'installed': true,
              'spritesheetUrl': '',
            },
            {
              'slug': 'boba',
              'displayName': 'Boba',
              'installed': false,
              'spritesheetUrl': 'https://petdex.example/boba.webp',
            },
          ],
        },
      });
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      NgScope(
        connManager: ConnectionManager(prefs),
        gateway: gateway,
        connections: [gateway.connection],
        switchTo: (_) async {},
        addGateway: () async {},
        signOut: (_) async {},
        reload: () async {},
        signInAgain: () async {},
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: nextGenTheme(Brightness.dark, NextGenLook.instance),
          builder: (context, child) => NgLocalizationScope(child: child!),
          home: const NgPetsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Snow Dragon'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('ng-pet-favourite-boba')));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.star), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'boba');
    await tester.pumpAndSettle();

    expect(find.text('Boba'), findsOneWidget);
    expect(find.text('Snow Dragon'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    gateway.dispose();
  });
}
