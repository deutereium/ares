import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:hermes_android/core/models/session.dart';
import 'package:hermes_android/nextgen/data/artifacts.dart';
import 'package:hermes_android/nextgen/data/artifacts_cache.dart';
import 'package:hermes_android/nextgen/data/artifacts_index.dart';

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
    expect(
      artifacts.first.time,
      DateTime.fromMillisecondsSinceEpoch(1795925530000),
    );
  });

  test('millisecond message timestamps are not scaled twice', () {
    final artifacts = ngCollectArtifactsForSession(_session(), [
      {
        'role': 'assistant',
        'timestamp': 1795925550000,
        'content': 'MEDIA:/work/out/report.pdf',
      },
    ]);

    expect(artifacts.single.timestamp, 1795925550000);
    expect(
      artifacts.single.time,
      DateTime.fromMillisecondsSinceEpoch(1795925550000),
    );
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

  test('indexing continues after the page is gone and writes the cache',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final key = NgArtifactsCache.keyFor(
      connectionId: 'c1',
      profile: 'aleph',
      gateway: 'https://gateway.example',
    );
    final release = Completer<void>();
    var loads = 0;
    final controller = NgArtifactsController(
      cache: () => NgArtifactsCache(prefs, key),
      sessionList: () => [_session()],
      sessionRefresher: () async {},
      loadPage: (session, {required limit, required offset}) async {
        loads++;
        await release.future;
        return [
          {
            'role': 'assistant',
            'timestamp': 1795925550,
            'content': 'MEDIA:/work/out/report.pdf',
          },
        ];
      },
    );

    final first = controller.refresh();
    // A reopened page joins the run that is still in flight.
    expect(identical(first, controller.refresh()), isTrue);
    expect(controller.loading, isTrue);

    // The Artifacts page is gone by now; the run still finishes and caches.
    release.complete();
    await first;
    await pumpEventQueue();

    expect(loads, 1);
    expect(controller.artifacts.single.value, '/work/out/report.pdf');
    final restored = NgArtifactsCache(prefs, key).read();
    expect(restored.single.value, '/work/out/report.pdf');
    controller.dispose();
  });

  test('switching gateways drops the in-flight index', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final key = NgArtifactsCache.keyFor(
      connectionId: 'c1',
      profile: 'aleph',
      gateway: 'https://gateway.example',
    );
    final release = Completer<void>();
    final controller = NgArtifactsController(
      cache: () => NgArtifactsCache(prefs, key),
      sessionList: () => [_session()],
      sessionRefresher: () async {},
      loadPage: (session, {required limit, required offset}) async {
        await release.future;
        return [
          {
            'role': 'assistant',
            'timestamp': 1795925550,
            'content': 'MEDIA:/work/out/report.pdf',
          },
        ];
      },
    );

    final run = controller.refresh();
    controller.reset();
    release.complete();
    await run;
    await pumpEventQueue();

    expect(controller.artifacts, isEmpty);
    expect(NgArtifactsCache(prefs, key).read(), isEmpty);
    controller.dispose();
  });
}
