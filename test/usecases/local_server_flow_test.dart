// The app's real wiring for the local server (buildLocalServerUseCases)
// talking to a real LocalServer over HTTP. Only Claude is faked.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:codictionary/composition/app_dependencies.dart';
import 'package:codictionary/data/local_server/local_server_client.dart';
import 'package:codictionary/domain/exceptions/service_exceptions.dart';
import 'package:codictionary/domain/exceptions/storage_exceptions.dart';
import 'package:codictionary/domain/usecases/add_word.dart';
import 'package:codictionary/presentation/app_scope.dart';

import '../../tools/server/claude_cli.dart';
import '../../tools/server/local_server.dart';

const _token = 'flow-token-0123456789';

void main() {
  late Directory root;
  late LocalServer server;
  late Uri base;
  ClaudeRunner? runner;

  Future<void> startServer({bool claude = true}) async {
    server = LocalServer(
      webDir: Directory('${root.path}/web'),
      dataDir: Directory('${root.path}/data'),
      token: _token,
      claudeAvailable: claude,
      claude: (r) => runner?.call(r) ?? mockClaude(r),
    );
    final http = await server.start(address: InternetAddress.loopbackIPv4);
    base = Uri.parse('http://127.0.0.1:${http.port}/');
  }

  /// One device opening the app: a fresh client and object graph.
  Future<AppUseCases> openApp() async {
    final client = LocalServerClient(base, token: _token);
    final status = await client.status();
    expect(status, isNotNull, reason: 'the app finds the server');
    return buildLocalServerUseCases(client, status!);
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('codictionary_flow_');
    runner = null;
    await startServer();
  });

  tearDown(() async {
    await server.close();
    await root.delete(recursive: true);
  });

  test('words, explanations and settings live on the computer', () async {
    final phone = await openApp();
    final ru = await phone.translateWord('apple');
    final word = await phone.addWord(
      AddWordParams(source: 'apple', target: ru),
    );
    final explanation = await phone.explainWord.short('apple');
    await phone.updateWord(word.copyWith(shortExplanation: explanation));

    // The computer (another device) and a restart both see the same data.
    final computer = await openApp();
    final words = await computer.getAllWords();
    expect(words.single.source, 'apple');
    expect(words.single.target, 'перевод «apple»');
    expect(words.single.shortExplanation, contains('apple'));

    // It is a real file in the data folder, with a .bak of the previous one.
    final store = server.storeDir.path;
    expect(
      File('$store/dictionary.json').readAsStringSync(),
      contains('apple'),
    );
    expect(File('$store/dictionary.json.bak').existsSync(), isTrue);
  });

  test('a backup is saved on the computer and can be restored', () async {
    final app = await openApp();
    await app.addWord(const AddWordParams(source: 'pear', target: 'груша'));
    final location = await app.saveBackupFile();
    expect(location, startsWith(server.backupDir.path));

    final files = await app.backupFiles.list();
    expect(files, hasLength(1));
    final snapshot = app.parseBackup(await app.backupFiles.read(files.single));
    expect(snapshot.words.single.source, 'pear');
  });

  test('Claude failures arrive as service errors the UI can word', () async {
    runner = (r) async => throw const ClaudeFailure('quotaExceeded');
    final app = await openApp();
    await expectLater(
      app.explainWord.short('apple'),
      throwsA(
        isA<ServiceException>()
            .having((e) => e.service, 'service', 'Claude')
            .having((e) => e.failure, 'failure', ServiceFailure.quotaExceeded),
      ),
    );
  });

  test('without Claude on the computer the app runs in local mode', () async {
    await server.close();
    await startServer(claude: false);
    final app = await openApp();
    expect(app.explainWord.isAvailable, isFalse);
    expect(app.translateWord.isAvailable, isFalse);
  });

  test('when the server stops, nothing is lost and errors are clear', () async {
    final app = await openApp();
    await app.addWord(const AddWordParams(source: 'pear', target: 'груша'));
    await server.close();

    await expectLater(app.getAllWords(), throwsA(isA<StorageException>()));
    await expectLater(
      app.addWord(const AddWordParams(source: 'plum', target: 'слива')),
      throwsA(isA<StorageException>()),
    );

    await startServer(); // same data folder
    final again = await openApp();
    expect((await again.getAllWords()).map((w) => w.source), ['pear']);
  });
}
