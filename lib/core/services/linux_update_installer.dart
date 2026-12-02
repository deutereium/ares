import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import 'app_update_service.dart';

/// Downloads a Linux bundle next to the running executable and swaps it in
/// after the process exits. The executable directory must be user-writable.
class LinuxUpdateInstaller {
  LinuxUpdateInstaller([this._client]);

  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.linux;

  static const requestTimeout = Duration(seconds: 10);

  HttpClient? _client;
  String? _preparedCommit;

  String get _targetDir => File(Platform.resolvedExecutable).parent.path;

  Directory _staging(AppReleaseBundle bundle) =>
      Directory('$_targetDir.staging-${bundle.commit}');

  Directory _downloadDir(AppReleaseBundle bundle) =>
      Directory('$_targetDir.download-${bundle.commit}');

  Future<bool> hasPreparedUpdate(AppReleaseBundle bundle) async {
    if (!supported) return false;
    try {
      final staging = _staging(bundle);
      final ready = File('${staging.path}/.ready');
      if (!await ready.exists() || !await File('${staging.path}/ares').exists()) {
        return false;
      }
      final marker = await ready.readAsString();
      final valid = marker.trim() == bundle.sha256;
      if (valid) _preparedCommit = bundle.commit;
      return valid;
    } catch (_) {
      return false;
    }
  }

  Future<void> download({
    required AppReleaseBundle bundle,
    void Function(int received, int total)? onProgress,
  }) async {
    if (!supported) throw StateError('Linux updates are not supported here');
    final download = _downloadDir(bundle);
    final staging = _staging(bundle);
    await _deleteIfExists(download);
    await _deleteIfExists(staging);
    await download.create(recursive: true);
    final archive = File('${download.path}/bundle.tar.gz');
    final client = _client ??= HttpClient()
      ..connectionTimeout = requestTimeout;
    var received = 0;
    try {
      final request = await client.getUrl(bundle.url);
      request.headers.set(HttpHeaders.userAgentHeader, 'ares-desktop-update');
      final response = await request.close().timeout(requestTimeout);
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('Update download failed (${response.statusCode})');
      }
      final sink = archive.openWrite();
      final hashSink = _DigestSink();
      final hashInput = sha256.startChunkedConversion(hashSink);
      try {
        await for (final chunk in response.timeout(requestTimeout)) {
          received += chunk.length;
          if (received > bundle.size || received > AppReleaseBundle.maxBytes) {
            throw const HttpException('Update download is larger than expected');
          }
          sink.add(chunk);
          hashInput.add(chunk);
          onProgress?.call(received, bundle.size);
        }
        await sink.flush();
      } finally {
        hashInput.close();
        await sink.close();
      }
      if (received != bundle.size) {
        throw const HttpException('Update download is incomplete');
      }
      if (hashSink.value?.toString() != bundle.sha256) {
        throw const HttpException('Update checksum does not match');
      }
      await staging.create(recursive: true);
      final tar = await Process.run('tar', [
        '-xzf',
        archive.path,
        '-C',
        staging.path,
      ]);
      if (tar.exitCode != 0) {
        throw ProcessException('tar', const [], '${tar.stderr}'.trim());
      }
      final executable = File('${staging.path}/ares');
      if (!await executable.exists()) {
        throw const FileSystemException('Bundle has no ares executable');
      }
      await File(
        '${staging.path}/.ready',
      ).writeAsString('${bundle.sha256}\n', flush: true);
      _preparedCommit = bundle.commit;
    } catch (_) {
      await _deleteIfExists(staging);
      rethrow;
    } finally {
      await _deleteIfExists(download);
    }
  }

  /// Starts a detached helper that waits for this process to exit, replaces
  /// the bundle, and relaunches the new binary.
  Future<void> applyAndRestart(AppReleaseBundle bundle) async {
    if (!supported) throw StateError('Linux updates are not supported here');
    if (_preparedCommit != bundle.commit &&
        !await hasPreparedUpdate(bundle)) {
      throw StateError('No verified update is prepared');
    }
    final staging = _staging(bundle);
    final target = _targetDir;
    final script = File(
      '${Directory.systemTemp.path}/ares-update-$pid.sh',
    );
    await script.writeAsString('''
#!/bin/sh
set -e
pid="\$1"
target="\$2"
staging="\$3"
log="\${target}.update.log"
exec >>"\$log" 2>&1
while kill -0 "\$pid" 2>/dev/null; do sleep 0.2; done
rm -rf "\${target}.old"
mv "\$target" "\${target}.old"
if ! mv "\$staging" "\$target"; then
  mv "\${target}.old" "\$target"
  exit 1
fi
rm -rf "\${target}.old"
cd "\$(dirname "\$target")"
nohup "\$target/ares" >/dev/null 2>&1 &
''', flush: true);
    await Process.run('chmod', ['+x', script.path]);
    await Process.start(
      '/bin/sh',
      [script.path, '$pid', target, staging.path],
      mode: ProcessStartMode.detached,
    );
    await Future<void>.delayed(const Duration(milliseconds: 250));
    exit(0);
  }

  static Future<void> _deleteIfExists(Directory directory) async {
    try {
      if (await directory.exists()) await directory.delete(recursive: true);
    } catch (_) {
      // A stale directory we cannot remove will fail the next extract instead.
    }
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}
