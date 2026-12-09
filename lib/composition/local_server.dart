import 'package:flutter/foundation.dart';

import '../data/backup/create_backup_files.dart';
import '../data/local_server/local_server_client.dart';
import '../presentation/app_scope.dart';
import 'app_dependencies.dart';

/// When the web app was opened from the local Codictionary server, the use
/// cases that work through it; otherwise null (native builds, or the web
/// build hosted elsewhere), and the app keeps its own storage.
Future<AppUseCases?> connectLocalServer() async {
  if (!kIsWeb) return null;
  final server = LocalServerClient(Uri.base.resolve('/'));
  final status = await server.status();
  if (status == null) return null;
  return buildLocalServerUseCases(server, status, picker: createBackupFiles());
}
