// Disk cache for pet gateway bytes. A spritesheet is several MB and the
// gateway sends it over the socket only when its revision changes; keeping it
// on disk makes an app restart instant instead of re-downloading on every
// launch. Like the avatar cache, every failure is just a cache miss.
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

class PetSpriteCache {
  PetSpriteCache._();

  /// Sheets are large but change rarely; thumbs are small and cheap to refresh.
  static const Duration sheetMaxAge = Duration(days: 30);
  static const Duration thumbMaxAge = Duration(days: 7);

  static Future<Directory> _dir() async {
    final base = await getApplicationSupportDirectory();
    final dir = Directory('${base.path}/pets');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  static String _slug(String value) {
    final cleaned = value.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    return cleaned.isEmpty ? 'unknown' : cleaned;
  }

  static String _connection(String value) => _slug(value);

  static String _sheetName(String connectionId, String slug, String revision) {
    // The revision is part of the filename: a new sheet can never be mistaken
    // for a stale one, and an old revision naturally ages out.
    return 'sheet-${_connection(connectionId)}-${_slug(slug)}-${_slug(revision)}.img';
  }

  static String _thumbName(String connectionId, String slug) =>
      'thumb-${_connection(connectionId)}-${_slug(slug)}.png';

  static Future<Uint8List?> readSheet(
    String connectionId,
    String slug,
    String revision,
  ) =>
      _read(_sheetName(connectionId, slug, revision), sheetMaxAge);

  static Future<void> writeSheet(
    String connectionId,
    String slug,
    String revision,
    Uint8List bytes,
  ) =>
      _write(_sheetName(connectionId, slug, revision), bytes);

  static Future<Uint8List?> readThumb(String connectionId, String slug) =>
      _read(_thumbName(connectionId, slug), thumbMaxAge);

  static Future<void> writeThumb(
    String connectionId,
    String slug,
    Uint8List bytes,
  ) =>
      _write(_thumbName(connectionId, slug), bytes);

  static Future<Uint8List?> _read(String name, Duration maxAge) async {
    try {
      final file = File('${(await _dir()).path}/$name');
      if (!await file.exists()) return null;
      final stat = await file.stat();
      if (DateTime.now().difference(stat.modified) > maxAge) return null;
      final bytes = await file.readAsBytes();
      return bytes.isEmpty ? null : bytes;
    } catch (_) {
      return null;
    }
  }

  static Future<void> _write(String name, Uint8List bytes) async {
    if (bytes.isEmpty) return;
    try {
      final file = File('${(await _dir()).path}/$name');
      await file.writeAsBytes(bytes, flush: true);
    } catch (_) {
      // A cache miss is cheaper than a broken Pets page.
    }
  }

  /// Removes sheets for this connection that are older than [maxAge].
  /// Call after a successful refresh so old revisions do not pile up.
  static Future<void> pruneSheets(
    String connectionId, {
    Duration maxAge = sheetMaxAge,
  }) async {
    try {
      final dir = await _dir();
      final prefix = 'sheet-${_connection(connectionId)}-';
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.last;
        if (!name.startsWith(prefix)) continue;
        final stat = await entity.stat();
        if (DateTime.now().difference(stat.modified) > maxAge) {
          await entity.delete();
        }
      }
    } catch (_) {
      // Pruning is best-effort.
    }
  }
}
