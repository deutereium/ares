import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/local_secret_store.dart';

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('ares-secrets-');
  });

  tearDown(() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  LocalSecretStore create() =>
      LocalSecretStore(supportDirectory: () async => directory);

  test('persists values across instances and deletes them', () async {
    final store = create();
    await store.write('native_tokens.v1', '{"token":"value"}');

    final reopened = create();
    expect(await reopened.read('native_tokens.v1'), '{"token":"value"}');
    expect(await reopened.containsKey('native_tokens.v1'), isTrue);

    await reopened.delete('native_tokens.v1');
    expect(await reopened.read('native_tokens.v1'), isNull);
    expect(await create().read('native_tokens.v1'), isNull);
  });

  test('serialises concurrent writes without losing keys', () async {
    final store = create();
    await Future.wait(<Future<void>>[
      store.write('a', '1'),
      store.write('b', '2'),
      store.write('c', '3'),
    ]);

    final reopened = create();
    expect(await reopened.read('a'), '1');
    expect(await reopened.read('b'), '2');
    expect(await reopened.read('c'), '3');
  });

  test('keeps the file readable only by its owner', () async {
    if (Platform.isWindows) return;
    final store = create();
    await store.write('key', 'value');

    final stat = await File('${directory.path}/secrets.v1.json').stat();
    expect(stat.mode & 0x1FF, 0x180);
  });
}
