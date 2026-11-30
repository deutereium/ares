// Bots folders: their order is this device's, and a folder folds on tap.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/nextgen/data/nextgen_bots.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/bots_pane.dart';
import 'package:hermes_android/nextgen/ui/nextgen_scope.dart';
import 'package:shared_preferences/shared_preferences.dart';

SavedConnection _conn() => SavedConnection(
  id: 'c1',
  label: 'Home',
  host: '10.0.0.5',
  port: 9119,
  apiKey: '',
  desktopGatewayUrl: 'http://10.0.0.5:9119',
  singleLogin: true,
  signInMethod: 'none',
);

class _FakeGateway extends NextGenGateway {
  _FakeGateway() : super(_conn());

  Future<Map<String, dynamic>> Function(
    String method,
    Map<String, dynamic> params,
  )?
  onCall;

  @override
  Future<Map<String, dynamic>> call(
    String method,
    Map<String, dynamic> params, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final handler = onCall;
    if (handler == null) return <String, dynamic>{};
    return Map<String, dynamic>.from(await handler(method, params));
  }
}

Map<String, dynamic> _row({
  required String name,
  String? sectionName,
  String? sectionId,
}) => {
  'name': name,
  'path': '/home/serei/.hermes/profiles/$name',
  'is_default': true,
  'description': '',
  'has_avatar': false,
  'ui_meta': {
    'hermes-bots': {
      'title': name,
      'sectionName': ?sectionName,
      'sectionId': ?sectionId,
    },
  },
  'ui_meta_revisions': {'hermes-bots': 1},
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences prefs;
  late _FakeGateway gateway;
  late NgScope scope;
  late NgBotsModel model;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    gateway = _FakeGateway();
    scope = NgScope(
      connManager: ConnectionManager(prefs),
      gateway: gateway,
      connections: [_conn()],
      switchTo: (_) async {},
      addGateway: () async {},
      signOut: (_) async {},
      reload: () async {},
      signInAgain: () async {},
      child: const SizedBox.shrink(),
    );
    model = NgBotsModel(scope);
  });

  tearDown(() {
    model.dispose();
    gateway.dispose();
  });

  Future<void> seed(List<Map<String, dynamic>> rows) async {
    gateway.onCall = (method, params) async => switch (method) {
      'profiles.list' => {'profiles': rows},
      'groups.list' => {'rooms': []},
      _ => <String, dynamic>{},
    };
    await model.refresh();
  }

  List<Map<String, dynamic>> threeFolders() => [
    _row(name: 'alpha-bot', sectionName: 'Alpha', sectionId: 'sec-alpha'),
    _row(name: 'beta-bot', sectionName: 'Beta', sectionId: 'sec-beta'),
    _row(name: 'loose-bot'),
  ];

  test('folders start in name order and keep a reordered list', () async {
    await seed(threeFolders());

    expect(model.sectionNames, ['Alpha', 'Beta']);
    expect(model.botSections.keys, ['Alpha', 'Beta', 'unassigned']);

    model.reorderSection(0, 1);

    expect(model.sectionNames, ['Beta', 'Alpha']);
    expect(model.botSections.keys, ['Beta', 'Alpha', 'unassigned']);

    // The write is best effort, but the mock store applies it in a microtask.
    await Future<void>.delayed(Duration.zero);
    final again = NgBotsModel(scope);
    addTearDown(again.dispose);
    await again.refresh();
    expect(again.sectionNames, ['Beta', 'Alpha']);
  });

  testWidgets('tapping a folder header folds and unfolds its bots', (
    tester,
  ) async {
    await seed(threeFolders());

    await tester.pumpWidget(
      MaterialApp(
        theme: nextGenTheme(Brightness.light, NextGenLook.instance),
        home: Scaffold(
          body: NgBotsPane(
            model: model,
            onOpenBot: (_) {},
            onOpenGroup: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('ng-bot-alpha-bot')), findsOneWidget);
    expect(find.byKey(const Key('ng-bot-beta-bot')), findsOneWidget);

    await tester.tap(find.byKey(const Key('ng-bots-folder-Alpha')));
    await tester.pump();

    expect(find.byKey(const Key('ng-bot-alpha-bot')), findsNothing);
    expect(find.byKey(const Key('ng-bot-beta-bot')), findsOneWidget);

    await tester.tap(find.byKey(const Key('ng-bots-folder-Alpha')));
    await tester.pump();
    expect(find.byKey(const Key('ng-bot-alpha-bot')), findsOneWidget);
  });

  testWidgets('searching opens a folded folder', (tester) async {
    await seed(threeFolders());

    await tester.pumpWidget(
      MaterialApp(
        theme: nextGenTheme(Brightness.light, NextGenLook.instance),
        home: Scaffold(
          body: NgBotsPane(
            model: model,
            onOpenBot: (_) {},
            onOpenGroup: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const Key('ng-bots-folder-Alpha')));
    await tester.pump();
    expect(find.byKey(const Key('ng-bot-alpha-bot')), findsNothing);

    model.query = 'alpha';
    await tester.pump();
    expect(find.byKey(const Key('ng-bot-alpha-bot')), findsOneWidget);
  });
}
