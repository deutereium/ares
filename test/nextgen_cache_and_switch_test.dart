// Regressions for the NextGen caches and the New Chat profile switch:
//  - returning to the server default from another profile must open a chat;
//  - a fresher locally cached sessions row must survive a stale incoming list;
//  - the shared JSON cache must honour its TTL and stay best-effort.
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/session.dart';
import 'package:hermes_android/core/services/dashboard_api_client.dart';
import 'package:hermes_android/nextgen/data/ng_json_cache.dart';
import 'package:hermes_android/nextgen/ui/main_page.dart';
import 'package:hermes_android/nextgen/ui/sessions_sidebar.dart';
import 'package:shared_preferences/shared_preferences.dart';

Session _session(String id, double lastActive, {String title = 'chat'}) =>
    Session(
      id: id,
      title: title,
      model: 'm',
      source: 'cli',
      messageCount: 1,
      isActive: false,
      preview: '',
      startedAt: lastActive - 10,
      lastActive: lastActive,
    );

void main() {
  group('ngIsRedundantBlankNewChat', () {
    const blank = (isNew: true, empty: true, noWorkingDirectory: true);

    test('stays a no-op on a blank chat already on the own store', () {
      expect(
        ngIsRedundantBlankNewChat(
          targetProfile: null,
          currentProfile: null,
          isNew: blank.isNew,
          empty: blank.empty,
          noWorkingDirectory: blank.noWorkingDirectory,
          ownProfile: null,
        ),
        isTrue,
      );
    });

    test('switching back from another profile is not a no-op', () {
      expect(
        ngIsRedundantBlankNewChat(
          targetProfile: null,
          currentProfile: 'A',
          isNew: blank.isNew,
          empty: blank.empty,
          noWorkingDirectory: blank.noWorkingDirectory,
          ownProfile: null,
        ),
        isFalse,
      );
    });

    test('a non-blank chat is never suppressed', () {
      expect(
        ngIsRedundantBlankNewChat(
          targetProfile: null,
          currentProfile: null,
          isNew: blank.isNew,
          empty: false,
          noWorkingDirectory: blank.noWorkingDirectory,
          ownProfile: null,
        ),
        isFalse,
      );
    });

    test('selecting another profile is never suppressed', () {
      expect(
        ngIsRedundantBlankNewChat(
          targetProfile: 'B',
          currentProfile: 'A',
          isNew: blank.isNew,
          empty: blank.empty,
          noWorkingDirectory: blank.noWorkingDirectory,
          ownProfile: null,
        ),
        isFalse,
      );
    });
  });

  group('ngMergeIncomingSessions', () {
    test('keeps the cached row when it is newer than the incoming row', () {
      final local = [_session('a', 200, title: 'fresh')];
      final merged = ngMergeIncomingSessions([_session('a', 100)], local);
      expect(merged, hasLength(1));
      expect(merged.single.title, 'fresh');
      expect(merged.single.lastActive, 200);
    });

    test('takes the incoming row when it is newer', () {
      final local = [_session('a', 100, title: 'stale')];
      final merged = ngMergeIncomingSessions([_session('a', 200)], local);
      expect(merged.single.title, 'chat');
      expect(merged.single.lastActive, 200);
    });

    test('does not resurrect a row the gateway no longer lists', () {
      final local = [_session('gone', 500), _session('a', 100)];
      final merged = ngMergeIncomingSessions([_session('a', 100)], local);
      expect(merged.map((s) => s.id), ['a']);
    });

    test('a partial listing keeps cached rows and sorts by recency', () {
      final local = [_session('gone', 500), _session('a', 200, title: 'fresh')];
      final merged = ngMergeIncomingSessions(
        [_session('a', 100), _session('b', 300)],
        local,
        pruneMissing: false,
      );
      expect(merged.map((s) => s.id), ['gone', 'b', 'a']);
      expect(merged.last.title, 'fresh');
    });

    test('an empty cache passes the incoming list through', () {
      final incoming = [_session('a', 10), _session('b', 20)];
      expect(ngMergeIncomingSessions(incoming, const []), same(incoming));
    });
  });

  group('ngGatewayListingComplete', () {
    test('a clean page is complete', () {
      expect(ngGatewayListingComplete(null, null), isTrue);
      expect(ngGatewayListingComplete(const [], const []), isTrue);
    });

    test('any profile read failure makes the page partial', () {
      expect(
        ngGatewayListingComplete([
          {'profile': 'researcher', 'error': 'database is locked'},
        ], const []),
        isFalse,
      );
      expect(
        ngGatewayListingComplete(const [], [
          {'profile': 'researcher', 'error': 'unreadable'},
        ]),
        isFalse,
      );
    });
  });

  group('NgJsonCache', () {
    test('reads its own fresh writes and ignores stale data', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final cache = NgJsonCache(prefs, 'test.cache');

      await cache.write('skills', [
        {'name': 'a', 'enabled': true},
      ]);
      final fresh = cache.read<List<dynamic>>(
        'skills',
        maxAge: const Duration(minutes: 5),
      );
      expect(fresh, hasLength(1));
      expect(fresh!.single['name'], 'a');

      expect(
        cache.read<List<dynamic>>(
          'skills',
          maxAge: const Duration(milliseconds: -1),
        ),
        isNull,
      );
      // An offline fallback still sees the stale copy.
      expect(cache.peek<List<dynamic>>('skills'), hasLength(1));
    });

    test('corrupt entries are plain misses', () async {
      SharedPreferences.setMockInitialValues({'test.cache.bad': 'not json'});
      final prefs = await SharedPreferences.getInstance();
      final cache = NgJsonCache(prefs, 'test.cache');
      expect(cache.read<List<dynamic>>('bad'), isNull);
      expect(cache.peek<List<dynamic>>('bad'), isNull);
    });
  });
}
