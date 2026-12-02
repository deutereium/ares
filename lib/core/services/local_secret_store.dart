import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// File-backed secret store for Linux desktops.
///
/// `flutter_secure_storage` on Linux needs an unlocked Secret Service
/// (gnome-keyring or KWallet). A headless or autologin session often has a
/// locked collection, and then every write fails with `KeyringLocked`, so the
/// app can save neither a browser sign-in nor a saved connection. Keeping the
/// same bounded key/value data in the app support directory (mode 0600) lets
/// those sessions work without a keyring.
class LocalSecretStore {
  LocalSecretStore({Future<Directory> Function()? supportDirectory})
    : _supportDirectory = supportDirectory ?? getApplicationSupportDirectory;

  static final LocalSecretStore instance = LocalSecretStore();

  static const String _fileName = 'secrets.v1.json';

  final Future<Directory> Function() _supportDirectory;
  final Map<String, String> _values = <String, String>{};
  Future<void>? _tail;
  bool _loaded = false;
  File? _file;

  Future<String?> read(String key) => _serialized(() async => _values[key]);

  Future<bool> containsKey(String key) =>
      _serialized(() async => _values.containsKey(key));

  Future<void> write(String key, String value) => _serialized(() async {
    _values[key] = value;
    await _flush();
  });

  Future<void> delete(String key) => _serialized(() async {
    if (_values.remove(key) == null) return;
    await _flush();
  });

  /// Serialises read-modify-write cycles. Every caller of one instance shares
  /// the same file, so an unserialised flush could drop a concurrent key.
  Future<T> _serialized<T>(Future<T> Function() action) {
    final previous = _tail;
    final completer = Completer<void>();
    final tail = completer.future;
    _tail = tail;
    Future<T> run() async {
      try {
        if (previous != null) await previous;
        await _load();
        return await action();
      } finally {
        if (identical(_tail, tail)) _tail = null;
        completer.complete();
      }
    }

    return run();
  }

  Future<void> _load() async {
    if (_loaded) return;
    final directory = await _supportDirectory();
    await directory.create(recursive: true);
    final file = File('${directory.path}/$_fileName');
    _file = file;
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map) {
        for (final entry in decoded.entries) {
          final value = entry.value;
          if (value is String) _values[entry.key.toString()] = value;
        }
      }
    } on PathNotFoundException {
      // First run.
    } catch (_) {
      // A damaged file must not block startup; the next write replaces it.
    }
    _loaded = true;
  }

  Future<void> _flush() async {
    final file = _file;
    if (file == null) throw StateError('Secret store is not loaded.');
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(jsonEncode(_values), flush: true);
    await _restrictToOwner(temporary);
    await temporary.rename(file.path);
  }

  static Future<void> _restrictToOwner(File file) async {
    if (Platform.isWindows) return;
    try {
      await Process.run('chmod', <String>['600', file.path]);
    } catch (_) {
      // The file still lives in the user's private support directory.
    }
  }
}
