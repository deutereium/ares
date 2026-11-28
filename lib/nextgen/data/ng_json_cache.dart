// Small persisted JSON cache for read-mostly gateway metadata. A miss, stale
// entry or failed write is always just a cache miss: pages fall back to the
// network and never depend on the cache being healthy.
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

class NgJsonCache {
  const NgJsonCache(this._prefs, this._prefix);

  final SharedPreferences _prefs;
  final String _prefix;

  String _key(String key) => '$_prefix.$key';

  /// Fresh cached data, or null when missing, stale or corrupt.
  T? read<T>(String key, {Duration maxAge = const Duration(minutes: 5)}) {
    final raw = _prefs.getString(_key(key));
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final at = decoded['at'];
      if (at is! int) return null;
      if (DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(at)) >
          maxAge) {
        return null;
      }
      return decoded['data'] as T?;
    } catch (_) {
      return null;
    }
  }

  /// Cached data regardless of age, for an offline fallback after a failed
  /// refresh. Callers that need authoritative data use [read] instead.
  T? peek<T>(String key) {
    final raw = _prefs.getString(_key(key));
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map ? decoded['data'] as T? : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> write(String key, Object data) async {
    try {
      await _prefs.setString(
        _key(key),
        jsonEncode({'at': DateTime.now().millisecondsSinceEpoch, 'data': data}),
      );
    } catch (_) {
      // A cache miss is cheaper than a broken page.
    }
  }
}
