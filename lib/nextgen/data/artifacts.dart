// Cross-chat artifact index, reconstructed from transcripts.
//
// Hermes Desktop's Artifacts panel does not use a gateway listing RPC: it reads
// the 30 most recent sessions, pages through their messages and scrapes
// artifact candidates out of assistant text and tool results (`artifact-utils.ts`
// in apps/desktop). This file is the Dart counterpart. Keeping extraction here,
// free of widgets and IO, makes it testable and lets the page stay one page of
// history at a time.
import 'dart:convert';

import '../../core/models/session.dart';
import '../../core/utils/media_tags.dart';

enum NgArtifactKind { image, file, link }

/// One artifact discovered in a session's transcript.
class NgArtifact {
  const NgArtifact({
    required this.id,
    required this.kind,
    required this.value,
    required this.label,
    required this.session,
    required this.sessionTitle,
    required this.timestamp,
  });

  final String id;
  final NgArtifactKind kind;
  final String value;
  final String label;
  final Session session;
  final String sessionTitle;

  /// Unix milliseconds, from the producing message (falling back to the
  /// session). The transcript stores seconds; extraction normalises to millis.
  final double timestamp;

  DateTime? get time => timestamp > 0
      ? DateTime.fromMillisecondsSinceEpoch(timestamp.round())
      : null;
}

/// Loads one page of stored messages for [session]. The caller owns profile
/// routing and any generation guarding.
typedef NgArtifactPageLoader =
    Future<List<Map<String, dynamic>>> Function(
      Session session, {
      required int limit,
      required int offset,
    });

const int ngArtifactMessagePageSize = 100;

final RegExp _markdownImage = RegExp(r'!\[([^\]]*)\]\(([^)\s]+)\)');
final RegExp _markdownLink = RegExp(r'\[([^\]]+)\]\(([^)\s]+)\)');
final RegExp _url = RegExp(r'https?://[^\s<>\x22\x27`]+');
final RegExp _path = RegExp(
  r'(?:^|[\s("])((?:/|~/|\.\.?/|\\)[^\s"`<>]+)',
  caseSensitive: false,
);
final RegExp _windowsPath = RegExp(
  r'(?:^|[\s("])([A-Za-z]:[\\/][^\s"`<>]+)',
  caseSensitive: false,
);
final RegExp _imageExt = RegExp(
  r'\.(?:png|jpe?g|gif|webp|svg|bmp)(?:\?.*)?$',
  caseSensitive: false,
);
final RegExp _fileExt = RegExp(
  r'\.(?:png|jpe?g|gif|webp|svg|bmp|pdf|txt|json|md|csv|xlsx?|docx?|pptx?|html|zip|tar|gz|avi|flac|m4a|mkv|mp3|ogg|opus|wav|webm|mp4|mov)(?:\?.*)?$',
  caseSensitive: false,
);
final RegExp _artifactFilePath = RegExp(
  r'^(?:file:|/|[~.][\\/]|\.\.[\\/]|[a-z]:[\\/]|\\\\)',
  caseSensitive: false,
);
final RegExp _producerTool = RegExp(
  r'(?:^|_)(?:creat(?:e|ion)|download|export|generat(?:e|ion)|render|save|speech|tts|write)(?:_|$)',
  caseSensitive: false,
);
final RegExp _strongToolKey = RegExp(
  r'^(?:artifact_(?:file|image|path|url)|files?_(?:created|modified|written)|generated_(?:file|image|path|url)|media_tag|output_(?:file|path|url)|result_(?:file|path|url)|saved_to|screenshot_path)$',
  caseSensitive: false,
);
final RegExp _producerToolKey = RegExp(
  r'^(?:artifact(?:s|_(?:file|image|path|url))?|attachment(?:s|_(?:file|image|path|url))?|download(?:s|_(?:file|path|url))?|(?:audio|image|video)(?:_(?:file|path|url))?|file_path|local_path|media(?:_(?:file|path|url))?|path)$',
  caseSensitive: false,
);
final RegExp _screenshotPath = RegExp(
  r'Screenshot path:\s*([^\r\n<>]+)',
  caseSensitive: false,
);
final RegExp _shellOutputKey = RegExp(r'^(?:output|stdout|path)$');
final RegExp _untrustedToolResult = RegExp(
  r'^<untrusted_tool_result\b[^>]*>\s*',
  caseSensitive: false,
);
final RegExp _pipCacheDir = RegExp(
  r'/(?:\.cache/pip|library/caches/pip|appdata/local/pip/cache)/',
  caseSensitive: false,
);
final RegExp _wheel = RegExp(r'\.whl(?:\.metadata)?$', caseSensitive: false);
final RegExp _packageIndexDist = RegExp(
  r'/packages/.+\.(?:tar\.gz|tar\.bz2|zip|egg)(?:\.metadata)?$',
  caseSensitive: false,
);

bool _isPathOrUrl(String value) =>
    value.startsWith('http://') ||
    value.startsWith('https://') ||
    value.startsWith('data:image/') ||
    _artifactFilePath.hasMatch(value);

bool _looksLikeArtifact(String value, {bool explicit = false}) {
  final path = value.replaceAll('\\', '/').toLowerCase();
  final isWheel = _wheel.hasMatch(path);
  final isCache = _pipCacheDir.hasMatch(path);
  final isPackageIndex =
      (value.startsWith('http://') || value.startsWith('https://')) &&
      _packageIndexDist.hasMatch(path);
  if (!explicit && (isCache || isWheel || isPackageIndex)) return false;
  if (value.startsWith('http://') ||
      value.startsWith('https://') ||
      value.startsWith('data:image/')) {
    return true;
  }
  if (!_isPathOrUrl(value)) return false;
  if (explicit) return true;
  return _imageExt.hasMatch(value) || _fileExt.hasMatch(value);
}

NgArtifactKind _kind(String value) {
  if (value.startsWith('data:image/') || _imageExt.hasMatch(value)) {
    return NgArtifactKind.image;
  }
  if (_artifactFilePath.hasMatch(value)) return NgArtifactKind.file;
  return NgArtifactKind.link;
}

String _normalize(String value) {
  // Tool results often embed JSON-escaped newlines; a bare URL regex would
  // otherwise swallow the next line's filename into this one.
  var trimmed = value.split(RegExp(r'\\[rn]')).first.trim();
  for (var i = 0; i < 3; i++) {
    if (trimmed.length >= 2 &&
        ((trimmed.startsWith('"') && trimmed.endsWith('"')) ||
            (trimmed.startsWith("'") && trimmed.endsWith("'")) ||
            (trimmed.startsWith('`') && trimmed.endsWith('`')))) {
      trimmed = trimmed.substring(1, trimmed.length - 1).trim();
    } else {
      break;
    }
  }
  return trimmed
      .replaceAll(RegExp(r'[`*]+$'), '')
      .replaceAll(RegExp(r'[),.;]+$'), '')
      .replaceAll(RegExp(r'[\\]+$'), '');
}

String _unquoteMediaValue(String value) {
  var trimmed = value.trim();
  if (trimmed.length >= 2 &&
      ((trimmed.startsWith('"') && trimmed.endsWith('"')) ||
          (trimmed.startsWith("'") && trimmed.endsWith("'")) ||
          (trimmed.startsWith('`') && trimmed.endsWith('`')))) {
    return trimmed.substring(1, trimmed.length - 1);
  }
  return trimmed.replaceAll(RegExp(r'''[`"'*_]{1,3}$'''), '');
}

/// `media-artifact://` links are decoded back to their gateway path.
String _decodeHref(String value) => mediaPathFromArtifactHref(value) ?? value;

String _label(String value) {
  final uri = Uri.tryParse(value);
  if (uri != null && uri.hasScheme && uri.path.isNotEmpty) {
    final segments = uri.path.split('/').where((s) => s.isNotEmpty).toList();
    if (segments.isNotEmpty) return segments.last;
  }
  final parts = value.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).toList();
  return parts.isEmpty ? value : parts.last;
}

double _timestamp(Object? value) {
  final number = value is num
      ? value.toDouble()
      : value is String
      ? double.tryParse(value)
      : null;
  if (number == null || number <= 0) return 0;
  // Stored session timestamps are Unix seconds; larger values are millis.
  return number < 10000000000 ? number * 1000 : number;
}

String _messageText(Map<String, dynamic> message) {
  for (final key in const ['content', 'text', 'context']) {
    final value = message[key];
    if (value is String && value.trim().isNotEmpty) return value;
  }
  return '';
}

Object? _parseJson(String text) {
  if (text.trim().isEmpty) return null;
  try {
    return jsonDecode(text);
  } catch (_) {
    return null;
  }
}

List<Object?> _toolPayloads(String text) {
  final result = <Object?>[];
  final parsed = _parseJson(text);
  if (parsed != null) result.add(parsed);
  final open = _untrustedToolResult.firstMatch(text);
  if (open != null) {
    const closeTag = '</untrusted_tool_result>';
    final close = text.lastIndexOf(closeTag);
    if (close > open.end) {
      var wrapped = text.substring(open.end, close).trim();
      final split = wrapped.indexOf('\n\n');
      if (split != -1) wrapped = wrapped.substring(split + 2).trim();
      final inner = _parseJson(wrapped);
      if (inner != null) result.add(inner);
    }
  }
  return result;
}

void _collectStrings(Object? value, String keyPath, void Function(String, String) visit) {
  if (value is String) {
    visit(value, keyPath);
    return;
  }
  if (value is List) {
    for (var i = 0; i < value.length; i++) {
      _collectStrings(value[i], '$keyPath.$i', visit);
    }
    return;
  }
  if (value is! Map) return;
  for (final entry in value.entries) {
    _collectStrings(
      entry.value,
      keyPath.isEmpty ? '${entry.key}' : '$keyPath.${entry.key}',
      visit,
    );
  }
}

bool _explicitToolKey(String keyPath, bool producer) {
  for (final segment in keyPath.split('.')) {
    if (segment.isEmpty || int.tryParse(segment) != null) continue;
    if (_strongToolKey.hasMatch(segment)) return true;
    if (producer && _producerToolKey.hasMatch(segment)) return true;
  }
  return false;
}

List<String> _valuesFromText(String text) {
  final values = <String>[];
  void push(String value) {
    final normalized = _normalize(value);
    if (normalized.isNotEmpty) values.add(normalized);
  }

  for (final ref in extractMediaTagRefs(text)) {
    push(_unquoteMediaValue(ref.path));
  }
  for (final match in _markdownImage.allMatches(text)) {
    push(match.group(2) ?? '');
  }
  for (final match in _markdownLink.allMatches(text)) {
    if (match.start > 0 && text[match.start - 1] == '!') continue;
    final value = _decodeHref(match.group(2) ?? '');
    if (_looksLikeArtifact(value)) push(value);
  }
  for (final match in _url.allMatches(text)) {
    final value = match.group(0) ?? '';
    if (_looksLikeArtifact(value)) push(value);
  }
  for (final match in _path.allMatches(text)) {
    push(match.group(1) ?? '');
  }
  for (final match in _windowsPath.allMatches(text)) {
    push(match.group(1) ?? '');
  }
  return values;
}

List<String> _valuesFromMessage(Map<String, dynamic> message) {
  final values = <String>[];
  final text = _messageText(message);
  final role = message['role']?.toString();

  if (role == 'assistant') {
    if (text.isNotEmpty) values.addAll(_valuesFromText(text));
    return values;
  }
  if (role != 'tool') return values;

  final name = (message['tool_name'] ?? message['name'] ?? '')
      .toString()
      .trim()
      .toLowerCase();
  final producer =
      _producerTool.hasMatch(name) || name.startsWith('bfl_flux3_');
  final terminal = name == 'terminal';

  if (text.isNotEmpty && (producer || terminal)) {
    values.addAll(_valuesFromText(text));
  }
  if (name == 'browser_vision' && text.isNotEmpty) {
    for (final match in _screenshotPath.allMatches(text)) {
      values.add((match.group(1) ?? '').trim());
    }
  }

  final payloads = _toolPayloads(text);
  final content = message['content'];
  if (content is Map) {
    if (content['_multimodal'] == true) {
      final meta = content['meta'];
      if (meta != null) payloads.add(meta);
    } else {
      payloads.add(content);
    }
  } else if (content is List) {
    payloads.add(content);
  }

  for (final payload in payloads) {
    _collectStrings(payload, 'tool_result', (value, keyPath) {
      final segments = keyPath
          .split('.')
          .where((s) => s.isNotEmpty && int.tryParse(s) == null)
          .toList();
      final shellOutput =
          terminal && segments.any((s) => _shellOutputKey.hasMatch(s));
      if (!shellOutput && !_explicitToolKey(keyPath, producer)) return;
      if (shellOutput) {
        values.addAll(_valuesFromText(value));
        return;
      }
      for (final ref in extractMediaTagRefs(value)) {
        values.add(_unquoteMediaValue(ref.path));
      }
      final normalized = _normalize(_decodeHref(value));
      if (normalized.isNotEmpty && _looksLikeArtifact(normalized)) {
        values.add(normalized);
      }
    });
  }
  return values;
}

String _sessionTitle(Session session) {
  final title = session.title.trim();
  if (title.isNotEmpty) return title;
  final preview = session.preview.trim();
  return preview.isNotEmpty ? preview : 'Untitled session';
}

/// Collects deduplicated artifacts from one session's messages, newest first.
List<NgArtifact> ngCollectArtifactsForSession(
  Session session,
  List<Map<String, dynamic>> messages,
) {
  final found = <String, NgArtifact>{};
  final fallback = _timestamp(session.lastActive) > 0
      ? _timestamp(session.lastActive)
      : _timestamp(session.startedAt);
  for (final message in messages) {
    final role = message['role']?.toString();
    if (role != 'assistant' && role != 'tool') continue;
    final time = _timestamp(message['timestamp']);
    for (final candidate in _valuesFromMessage(message)) {
      final value = _normalize(_decodeHref(candidate));
      if (value.isEmpty || !_looksLikeArtifact(value)) continue;
      final id = '${session.id}:$value';
      if (found.containsKey(id)) continue;
      found[id] = NgArtifact(
        id: id,
        kind: _kind(value),
        value: value,
        label: _label(value),
        session: session,
        sessionTitle: _sessionTitle(session),
        timestamp: time > 0 ? time : (fallback > 0 ? fallback : 0),
      );
    }
  }
  final artifacts = found.values.toList();
  artifacts.sort((a, b) => b.timestamp.compareTo(a.timestamp));
  return artifacts;
}

/// One page at a time so a long transcript never sits resident in memory.
///
/// [isCancelled] is polled between pages so a caller that has moved on (another
/// gateway, a disposed model) stops the walk instead of paying for the rest.
Future<List<NgArtifact>> ngLoadArtifacts({
  required List<Session> sessions,
  required NgArtifactPageLoader loadPage,
  void Function(int done, int total)? onProgress,
  bool Function()? isCancelled,
}) async {
  final all = <NgArtifact>[];
  var done = 0;
  for (final session in sessions) {
    if (isCancelled?.call() ?? false) break;
    final seen = <String, NgArtifact>{};
    try {
      var offset = 0;
      while (!(isCancelled?.call() ?? false)) {
        final messages = await loadPage(
          session,
          limit: ngArtifactMessagePageSize,
          offset: offset,
        );
        for (final artifact
            in ngCollectArtifactsForSession(session, messages)) {
          seen.putIfAbsent(artifact.id, () => artifact);
        }
        // Legacy backends ignore paging; an empty or short page ends it.
        if (messages.isEmpty || messages.length < ngArtifactMessagePageSize) {
          break;
        }
        offset += messages.length;
      }
      if (!(isCancelled?.call() ?? false)) all.addAll(seen.values);
    } catch (_) {
      // A session whose transcript cannot be read is skipped, like Desktop.
    }
    if (isCancelled?.call() ?? false) break;
    done++;
    onProgress?.call(done, sessions.length);
  }
  all.sort((a, b) => b.timestamp.compareTo(a.timestamp));
  return all;
}
