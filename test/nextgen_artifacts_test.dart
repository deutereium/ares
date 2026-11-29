import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:hermes_android/core/models/session.dart';
import 'package:hermes_android/nextgen/data/artifacts.dart';
import 'package:hermes_android/nextgen/data/artifacts_cache.dart';

Session _session() => const Session(
  id: 's1',
  title: 'Report chat',
  model: 'auto',
  source: 'telegram',
  messageCount: 4,
  isActive: false,
  preview: 'report',
  startedAt: 1795925482,
  lastActive: 1795925600,
);

void main() {
  test('assistant text yields explicit MEDIA tags, links and paths', () {
    final artifacts = ngCollectArtifactsForSession(_session(), [
      {
        'role': 'assistant',
        'timestamp': 1795925500,
        'content': 'Saved MEDIA:/work/out/report.pdf and '
            '[chart](https://example.com/chart.png) '
            '![diagram](/work/out/diagram.svg)',
      },
    ]);

    final values = artifacts.map((a) => a.value).toList();
    expect(values, contains('/work/out/report.pdf'));
    expect(values, contains('https://example.com/chart.png'));
    expect(values, contains('/work/out/diagram.svg'));
    expect(
      artifacts.where((a) => a.value == '/work/out/diagram.svg').single.kind,
      NgArtifactKind.image,
    );
    expect(
      artifacts.where((a) => a.value == '/work/out/report.pdf').single.kind,
      NgArtifactKind.file,
    );
  });

  test('producer tool payloads are indexed but pip downloads are not', () {
    final artifacts = ngCollectArtifactsForSession(_session(), [
      {
        'role': 'tool',
        'tool_name': 'generate_image',
        'timestamp': 1795925510,
        'content': {
          'artifact_path': '/work/out/poster.png',
          'note': 'not an artifact',
        },
      },
      {
        'role': 'tool',
        'name': 'terminal',
        'timestamp': 1795925520,
        'content': 'Downloading https://pypi.org/packages/pkg.whl\n'
            'wrote MEDIA:/work/out/final.csv',
      },
    ]);

    final values = artifacts.map((a) => a.value).toList();
    expect(values, contains('/work/out/poster.png'));
    expect(values, contains('/work/out/final.csv'));
    expect(values.where((v) => v.contains('.whl')), isEmpty);
    expect(values, isNot(contains('not an artifact')));
  });

  test('duplicates collapse and newest artifact comes first', () {
    final artifacts = ngCollectArtifactsForSession(_session(), [
      {
        'role': 'assistant',
        'timestamp': 1795925500,
        'content': 'MEDIA:/work/out/old.txt',
      },
      {
        'role': 'assistant',
        'timestamp': 1795925530,
        'content': 'MEDIA:/work/out/new.txt and again MEDIA:/work/out/old.txt',
      },
    ]);

    expect(artifacts.map((a) => a.value).toList(), [
      '/work/out/new.txt',
      '/work/out/old.txt',
    ]);
    expect(artifacts.first.timestamp, 1795925530000);
  });

  test('cache round-trips artifacts and keeps gateways separate', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final artifacts = ngCollectArtifactsForSession(_session(), [
      {
        'role': 'assistant',
        'timestamp': 1795925550,
        'content': 'MEDIA:/work/out/report.pdf',
      },
    ]);

    final key = NgArtifactsCache.keyFor(
      connectionId: 'c1',
      profile: 'aleph',
      gateway: 'https://gateway.example',
    );
    final cache = NgArtifactsCache(prefs, key);
    expect(cache.read(), isEmpty);
    await cache.write(artifacts);

    final restored = NgArtifactsCache(prefs, key).read();
    expect(restored, hasLength(1));
    expect(restored.single.value, '/work/out/report.pdf');
    expect(restored.single.kind, NgArtifactKind.file);
    expect(restored.single.session.id, 's1');
    expect(restored.single.session.source, 'telegram');
    expect(
      NgArtifactsCache(
        prefs,
        NgArtifactsCache.keyFor(
          connectionId: 'c2',
          profile: null,
          gateway: 'https://gateway.example',
        ),
      ).read(),
      isEmpty,
    );
  });
}
