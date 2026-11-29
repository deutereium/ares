// Owns the cross-chat artifact index for one gateway.
//
// Rebuilding reads up to 30 transcripts, so it must not be tied to the
// Artifacts page's lifetime: leaving the page used to abandon the result and
// the next visit started over. The controller lives on the sessions model,
// keeps an in-flight rebuild running after the page is disposed, and lets a
// reopened page join it or read the cache it just wrote.
import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/models/session.dart';
import 'artifacts.dart';
import 'artifacts_cache.dart';

typedef NgArtifactsCacheFactory = NgArtifactsCache Function();

class NgArtifactsController extends ChangeNotifier {
  NgArtifactsController({
    required NgArtifactsCacheFactory cache,
    required List<Session> Function() sessionList,
    required Future<void> Function() sessionRefresher,
    required NgArtifactPageLoader loadPage,
    this.sessionLimit = 30,
  }) : _cacheFactory = cache,
       _sessions = sessionList,
       _refreshSessions = sessionRefresher,
       _pageLoader = loadPage {
    _restoreCache();
  }

  /// At most the 30 recent chats Desktop indexes.
  final int sessionLimit;

  final NgArtifactsCacheFactory _cacheFactory;
  final List<Session> Function() _sessions;
  final Future<void> Function() _refreshSessions;
  final NgArtifactPageLoader _pageLoader;

  List<NgArtifact> _artifacts = const [];
  List<NgArtifact> get artifacts => _artifacts;

  bool _loading = false;
  bool get loading => _loading;

  int _done = 0;
  int get done => _done;

  int _total = 0;
  int get total => _total;

  String? _error;
  String? get error => _error;

  NgArtifactsCache? _cache;
  Future<void>? _run;
  int _generation = 0;
  bool _disposed = false;

  NgArtifactsCache get _cacheRef => _cache ??= _cacheFactory();

  void _restoreCache() {
    try {
      _artifacts = _cacheRef.read();
    } catch (_) {
      // A corrupt or unwritable cache is only a cold start.
      _artifacts = const [];
    }
  }

  /// Rebuilds the index, joining a run that is already in flight. The future
  /// completes when the joined or newly started run finishes.
  Future<void> refresh() {
    if (_disposed) return Future<void>.value();
    final existing = _run;
    if (existing != null) return existing;
    late final Future<void> tracked;
    tracked = _index().whenComplete(() {
      if (identical(_run, tracked)) _run = null;
    });
    _run = tracked;
    return tracked;
  }

  /// Drops the current gateway's index and restores the new one's cache.
  /// Called when the sessions model is pointed at another gateway/profile.
  void reset() {
    if (_disposed) return;
    _generation++;
    _run = null;
    _cache = null;
    _loading = false;
    _done = 0;
    _total = 0;
    _error = null;
    _restoreCache();
    notifyListeners();
  }

  bool _isCurrent(int generation) => !_disposed && generation == _generation;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> _index() async {
    final generation = ++_generation;
    _loading = true;
    _error = null;
    _done = 0;
    _total = 0;
    _notify();
    try {
      // Opening Artifacts before the drawer has ever loaded means there is
      // nothing to index yet; ask for one session page first.
      if (_sessions().isEmpty) {
        await _refreshSessions();
        if (!_isCurrent(generation)) return;
      }
      final sessions = _sessions().take(sessionLimit).toList(growable: false);
      final artifacts = await ngLoadArtifacts(
        sessions: sessions,
        loadPage: _pageLoader,
        isCancelled: () => !_isCurrent(generation),
        onProgress: (done, total) {
          if (!_isCurrent(generation)) return;
          _done = done;
          _total = total;
          _notify();
        },
      );
      if (!_isCurrent(generation)) return;
      _artifacts = artifacts;
      // The page may already be gone; the next visit reads this cache.
      unawaited(_cacheRef.write(artifacts));
    } catch (e) {
      if (_isCurrent(generation)) _error = '$e';
    } finally {
      if (_isCurrent(generation)) {
        _loading = false;
        _notify();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _run = null;
    super.dispose();
  }
}
