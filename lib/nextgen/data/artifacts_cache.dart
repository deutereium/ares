// Best-effort, per-gateway persistence for the cross-chat artifact index.
//
// Indexing reads many transcripts, so the previous result is shown immediately
// on reopen and refreshed in the background. A cache miss or corrupt entry is
// just a cold start: the network index remains authoritative.
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../core/models/session.dart';
import 'artifacts.dart';

class NgArtifactsCache {
  const NgArtifactsCache(this._prefs, this._key);

  final SharedPreferences _prefs;
  final String _key;

  static const _version = 1;
  static const _maxEntries = 400;

  /// Cache identity never mixes chats across saved gateways or profiles.
  static String keyFor({
    required String connectionId,
    required String? profile,
    required String gateway,
  }) =>
      'nextgen_artifacts_cache.$connectionId.${profile ?? ''}.$gateway';

  List<NgArtifact> read() {
    try {
      final raw = _prefs.getString(_key);
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! Map || decoded['v'] != _version) return const [];
      final sessions = <String, Session>{};
      for (final entry in (decoded['sessions'] as List? ?? const [])) {
        if (entry is! Map) continue;
        final row = Map<String, dynamic>.from(entry);
        final id = row['id']?.toString();
        if (id == null || id.isEmpty) continue;
        sessions[id] = Session.fromJson(row);
      }
      final artifacts = <NgArtifact>[];
      for (final entry in (decoded['artifacts'] as List? ?? const [])) {
        if (entry is! Map) continue;
        final row = Map<String, dynamic>.from(entry);
        final id = row['id']?.toString();
        final value = row['value']?.toString();
        final session = sessions[row['sessionId']?.toString()];
        if (id == null || value == null || session == null) continue;
        final kind = NgArtifactKind.values.firstWhere(
          (k) => k.name == row['kind'],
          orElse: () => NgArtifactKind.file,
        );
        artifacts.add(
          NgArtifact(
            id: id,
            kind: kind,
            value: value,
            label: row['label']?.toString() ?? value,
            session: session,
            sessionTitle:
                row['sessionTitle']?.toString() ?? _sessionTitle(session),
            timestamp: (row['timestamp'] as num?)?.toDouble() ?? 0,
          ),
        );
      }
      artifacts.sort((a, b) => b.timestamp.compareTo(a.timestamp));
      return artifacts;
    } catch (_) {
      return const [];
    }
  }

  static String _sessionTitle(Session session) =>
      session.title.trim().isNotEmpty
          ? session.title.trim()
          : session.preview.trim().isNotEmpty
          ? session.preview.trim()
          : 'Untitled session';

  Future<void> write(List<NgArtifact> artifacts) async {
    try {
      final sessions = <String, Map<String, dynamic>>{};
      final rows = <Map<String, dynamic>>[];
      for (final artifact in artifacts.take(_maxEntries)) {
        sessions.putIfAbsent(artifact.session.id, () => artifact.session.toJson());
        rows.add({
          'id': artifact.id,
          'kind': artifact.kind.name,
          'value': artifact.value,
          'label': artifact.label,
          'sessionId': artifact.session.id,
          'sessionTitle': artifact.sessionTitle,
          'timestamp': artifact.timestamp,
        });
      }
      await _prefs.setString(
        _key,
        jsonEncode({
          'v': _version,
          'sessions': sessions.values.toList(),
          'artifacts': rows,
        }),
      );
    } catch (_) {
      // Storage is best effort; the next refresh repopulates the index.
    }
  }
}
