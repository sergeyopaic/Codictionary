import 'dart:async';
import 'dart:convert';

import '../../domain/exceptions/storage_exceptions.dart';
import '../../domain/services/backup_files.dart';
import '../storage/storage_backend.dart';
import 'local_server_client.dart';

const _timeout = Duration(seconds: 20);

/// Keeps the app's data in the local server's folder, so every device that
/// opens the server shares one dictionary. `SafeJsonStorage` on top of it
/// still validates data and keeps `.bak` copies; the server writes each
/// file atomically.
class LocalServerBackend implements StorageBackend {
  LocalServerBackend(this._server);

  final LocalServerClient _server;

  Uri _key(String key) =>
      _server.uri('api/storage/${Uri.encodeComponent(key)}');

  @override
  String describe(String key) => 'the computer ($key)';

  @override
  Future<String?> read(String key) async {
    final int status;
    final List<int> body;
    try {
      final r = await _server.client
          .get(_key(key), headers: _server.headers())
          .timeout(_timeout);
      status = r.statusCode;
      body = r.bodyBytes;
    } catch (e) {
      throw StorageUnavailableException(
        'Could not reach Codictionary on the computer. Is the server running?',
        cause: e,
      );
    }
    if (status == 404) return null;
    if (status != 200) {
      throw StorageUnavailableException(
        'The computer could not read your data (error $status).',
      );
    }
    // Invalid UTF-8 is damage, not an access problem: decode leniently and
    // let SafeJsonStorage reject the content (same as the file backend).
    return utf8.decode(body, allowMalformed: true);
  }

  @override
  Future<void> write(String key, String value) async {
    final int status;
    try {
      final r = await _server.client
          .put(
            _key(key),
            headers: _server.headers({
              'Content-Type': 'text/plain; charset=utf-8',
            }),
            body: utf8.encode(value),
          )
          .timeout(_timeout);
      status = r.statusCode;
    } catch (e) {
      throw StorageWriteException(
        'Could not reach Codictionary on the computer. Nothing was saved.',
        cause: e,
      );
    }
    if (status != 200) {
      throw StorageWriteException(
        'The computer could not save your changes (error $status).',
        quotaExceeded: status == 507,
      );
    }
  }
}

/// Backups in the local server's `backups/` folder. Restoring from another
/// file still uses the browser's file chooser ([picker]).
class LocalServerBackupFiles implements BackupFiles {
  LocalServerBackupFiles(this._server, {BackupFiles? picker})
    : _picker = picker;

  final LocalServerClient _server;
  final BackupFiles? _picker;

  Uri _file(String name) =>
      _server.uri('api/backups/${Uri.encodeComponent(name)}');

  @override
  Future<String> save(String fileName, String contents) async {
    try {
      final r = await _server.client
          .put(
            _file(fileName),
            headers: _server.headers({
              'Content-Type': 'application/json; charset=utf-8',
            }),
            body: utf8.encode(contents),
          )
          .timeout(_timeout);
      if (r.statusCode == 200) {
        final json = jsonDecode(utf8.decode(r.bodyBytes));
        final location = json is Map ? json['location'] : null;
        return location is String ? location : fileName;
      }
      throw StorageWriteException(
        'The computer could not save the backup (error ${r.statusCode}).',
      );
    } on StorageException {
      rethrow;
    } catch (e) {
      throw StorageWriteException(
        'Could not reach Codictionary on the computer. No backup was saved.',
        cause: e,
      );
    }
  }

  @override
  Future<List<BackupFile>> list() async {
    try {
      final r = await _server.client
          .get(_server.uri('api/backups'), headers: _server.headers())
          .timeout(_timeout);
      if (r.statusCode != 200) {
        throw StorageUnavailableException(
          'The computer could not list backups (error ${r.statusCode}).',
        );
      }
      final json = jsonDecode(utf8.decode(r.bodyBytes));
      final items = json is Map ? json['backups'] : null;
      return [
        if (items is List)
          for (final b in items)
            if (b is Map &&
                b['name'] is String &&
                b['location'] is String &&
                DateTime.tryParse('${b['modified']}') != null)
              BackupFile(
                name: b['name'] as String,
                location: b['location'] as String,
                modified: DateTime.parse('${b['modified']}'),
              ),
      ];
    } on StorageException {
      rethrow;
    } catch (e) {
      throw StorageUnavailableException(
        'Could not reach Codictionary on the computer.',
        cause: e,
      );
    }
  }

  @override
  Future<String> read(BackupFile file) async {
    try {
      final r = await _server.client
          .get(_file(file.name), headers: _server.headers())
          .timeout(_timeout);
      if (r.statusCode != 200) {
        throw StorageUnavailableException(
          'The computer could not read ${file.name} (error ${r.statusCode}).',
        );
      }
      return utf8.decode(r.bodyBytes, allowMalformed: true);
    } on StorageException {
      rethrow;
    } catch (e) {
      throw StorageUnavailableException(
        'Could not reach Codictionary on the computer.',
        cause: e,
      );
    }
  }

  @override
  bool get canPick => _picker?.canPick ?? false;

  @override
  Future<String?> pick() async => _picker?.pick();
}
