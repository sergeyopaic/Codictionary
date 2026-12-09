// The local server (tools/serve.dart) over real HTTP, with Claude replaced
// by a fake runner and temporary folders for the web build and the data.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tools/server/claude_cli.dart';
import '../../tools/server/local_server.dart';

const _token = 'test-token-0123456789';

class _Reply {
  _Reply(this.status, this.body, this.headers);
  final int status;
  final String body;
  final HttpHeaders headers;
  Object? get json => jsonDecode(body);
}

class _Harness {
  late Directory root;
  late Directory web;
  late Directory data;
  late LocalServer server;
  late HttpServer http;
  final requests = <ClaudeRequest>[];
  ClaudeRunner? runner;

  Future<void> start({bool claudeAvailable = true, int parallel = 2}) async {
    root = await Directory.systemTemp.createTemp('codictionary_server_');
    web = await Directory('${root.path}/web/assets').create(recursive: true);
    web = web.parent;
    data = Directory('${root.path}/data');
    await File('${web.path}/index.html').writeAsString('<html>app</html>');
    await File('${web.path}/main.dart.js').writeAsString('// js');
    await File(
      '${web.path}/assets/.env',
    ).writeAsString('OPENAI_API_KEY=real-secret-value\nDEEPL_API_KEY=x:fx\n');
    await File('${root.path}/outside.txt').writeAsString('private');
    server = LocalServer(
      webDir: web,
      dataDir: data,
      token: _token,
      claudeAvailable: claudeAvailable,
      maxParallelClaude: parallel,
      claude: (r) {
        requests.add(r);
        return runner?.call(r) ?? mockClaude(r);
      },
    );
    http = await server.start(address: InternetAddress.loopbackIPv4);
  }

  Future<void> stop() async {
    await server.close();
    await root.delete(recursive: true);
  }

  Future<_Reply> send(
    String method,
    String path, {
    bool auth = true,
    String? cookie,
    Object? json,
    String? text,
  }) async {
    final client = HttpClient();
    try {
      final req = await client.openUrl(
        method,
        Uri.parse('http://127.0.0.1:${http.port}$path'),
      );
      req.followRedirects = false;
      if (auth) req.headers.set(LocalServer.tokenHeader, _token);
      if (cookie != null) req.headers.set('Cookie', cookie);
      if (json != null) {
        req.headers.contentType = ContentType.json;
        req.add(utf8.encode(jsonEncode(json)));
      } else if (text != null) {
        req.add(utf8.encode(text));
      }
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      return _Reply(res.statusCode, body, res.headers);
    } finally {
      client.close(force: true);
    }
  }
}

void main() {
  late _Harness h;

  setUp(() => h = _Harness());
  tearDown(() => h.stop());

  group('access', () {
    setUp(() => h.start());

    test('every page and API call needs the token', () async {
      expect((await h.send('GET', '/', auth: false)).status, 401);
      expect((await h.send('GET', '/api/status', auth: false)).status, 401);
      expect(
        (await h.send(
          'GET',
          '/api/storage/dictionary.json',
          auth: false,
        )).status,
        401,
      );
      expect((await h.send('GET', '/?t=wrong', auth: false)).status, 401);
      expect((await h.send('GET', '/api/status')).status, 200);
    });

    test(
      'the link keeps the token in a cookie and out of the address',
      () async {
        final r = await h.send('GET', '/?t=$_token', auth: false);
        expect(r.status, 302);
        expect(r.headers.value('location'), '/');
        final cookie = r.headers['set-cookie']!.single;
        expect(cookie, contains('${LocalServer.cookieName}=$_token'));
        expect(cookie.toLowerCase(), contains('httponly'));
        expect(cookie.toLowerCase(), contains('samesite=strict'));

        final page = await h.send(
          'GET',
          '/',
          auth: false,
          cookie: '${LocalServer.cookieName}=$_token',
        );
        expect(page.status, 200);
        expect(page.body, '<html>app</html>');
      },
    );
  });

  group('web build', () {
    setUp(() => h.start());

    test('is served with the right types', () async {
      final js = await h.send('GET', '/main.dart.js');
      expect(js.status, 200);
      expect(js.headers.contentType?.mimeType, 'text/javascript');
    });

    test('never hands out the API keys bundled in .env', () async {
      final env = await h.send('GET', '/assets/.env');
      expect(env.status, 200);
      expect(env.body, isNot(contains('real-secret-value')));
      expect(env.body, contains('OPENAI_API_KEY=\n'));
    });

    test('nothing outside the build folder can be read', () async {
      for (final path in [
        '/../outside.txt',
        '/%2e%2e/outside.txt',
        '/assets/%2e%2e/%2e%2e/outside.txt',
        '/..%5coutside.txt',
      ]) {
        final r = await h.send('GET', path);
        expect(r.status, isNot(200), reason: path);
        expect(r.body, isNot(contains('private')), reason: path);
      }
    });
  });

  group('storage', () {
    setUp(() => h.start());

    test('missing, then written atomically, then read back', () async {
      const path = '/api/storage/dictionary.json';
      expect((await h.send('GET', path)).status, 404);

      final put = await h.send('PUT', path, text: '[{"eng":"яблоко"}]');
      expect(put.status, 200);
      final got = await h.send('GET', path);
      expect(got.body, '[{"eng":"яблоко"}]');

      final files = h.server.storeDir.listSync().map(
        (e) => e.uri.pathSegments.last,
      );
      expect(files, ['dictionary.json'], reason: 'no temp file left behind');
    });

    test(
      'overlapping writes to one key all finish, the last one wins',
      () async {
        const path = '/api/storage/settings.json';
        await Future.wait([
          for (var i = 0; i < 10; i++) h.send('PUT', path, text: '{"n":$i}'),
        ]);
        final got = jsonDecode((await h.send('GET', path)).body) as Map;
        expect(got['n'], isA<int>());
        expect(h.server.storeDir.listSync(), hasLength(1));
      },
    );

    test('keys cannot point outside the data folder', () async {
      for (final key in ['..', '.hidden', '%2e%2e', 'a%2Fb', 'a%5Cb', '']) {
        final r = await h.send('PUT', '/api/storage/$key', text: 'x');
        expect(r.status, isNot(200), reason: key);
      }
      expect(h.server.storeDir.listSync(), isEmpty);
    });
  });

  group('Claude', () {
    test(
      'explanations: the word and kind reach Claude, the answer comes back',
      () async {
        await h.start();
        h.runner = (r) async => '**Яблоко** — фрукт.';

        final r = await h.send(
          'POST',
          '/api/explain',
          json: {'word': ' apple ', 'kind': 'long'},
        );
        expect(r.status, 200);
        expect(
          (r.json as Map)['text'],
          'Яблоко — фрукт.',
          reason: 'no Markdown',
        );
        final req = h.requests.single;
        expect(req.task, ClaudeTask.explainLong);
        expect(req.input, 'apple');
        expect(req.prompt, contains("'apple'"));
        expect(
          req.prompt,
          allOf(
            contains('«Синонимы»'),
            contains('три'),
            contains('отличается'),
          ),
          reason: 'in-depth: three synonyms and how the word differs',
        );
        expect(req.model, 'sonnet');
      },
    );

    test('a bad request never reaches Claude', () async {
      await h.start();
      for (final body in [
        {'word': '', 'kind': 'short'},
        {'word': 'apple', 'kind': 'poem'},
        {'word': 'x' * 300, 'kind': 'short'},
        {'text': 'apple'},
      ]) {
        final r = await h.send('POST', '/api/explain', json: body);
        expect(r.status, 400, reason: '$body');
      }
      expect(h.requests, isEmpty);
    });

    test('failures reach the app as service errors', () async {
      await h.start();
      for (final (code, status) in [
        ('quotaExceeded', 429),
        ('timeout', 504),
        ('unauthorized', 502),
        ('server', 502),
      ]) {
        h.runner = (r) async => throw ClaudeFailure(code, 'details');
        final r = await h.send(
          'POST',
          '/api/explain',
          json: {'word': 'apple', 'kind': 'short'},
        );
        expect(r.status, status, reason: code);
        expect(r.json, {'error': code}, reason: 'no raw output: $code');
      }
    });

    test('translations are cleaned up and remembered', () async {
      await h.start();
      h.runner = (r) async => '«Яблоко».\nПояснение, которое не нужно';

      Future<Object?> translate(String text) async =>
          (await h.send('POST', '/api/translate', json: {'text': text})).json;
      expect(await translate('Apple'), {'text': 'Яблоко'});
      expect(await translate('apple'), {'text': 'Яблоко'});
      expect(h.requests, hasLength(1), reason: 'the second one was cached');
      expect(h.requests.single.model, 'sonnet');
      expect(
        h.requests.single.prompt,
        startsWith('Слово или фраза на английском: Apple\n'),
        reason: 'the word stands on its own line, not at the end',
      );

      // An answer without Russian is an error, not a translation.
      h.runner = (r) async => 'gist';
      final english = await h.send(
        'POST',
        '/api/translate',
        json: {'text': 'gist'},
      );
      expect(english.status, 502);
      expect(english.json, {'error': 'invalidResponse'});

      // Claude sometimes repeats the word on the first line.
      h.runner = (r) async => 'to wander\n\nбродить, блуждать';
      expect(await translate('to wander'), {'text': 'бродить, блуждать'});
      // … or before a dash on the same line.
      h.runner = (r) async => 'Serendipity — счастливая случайность';
      expect(await translate('serendipity'), {
        'text': 'счастливая случайность',
      });
      // A dash that belongs to the translation stays.
      h.runner = (r) async => 'кто-то, что-то';
      expect(await translate('someone'), {'text': 'кто-то, что-то'});
      // … or before any other separator.
      for (final (word, answer, expected) in [
        ('jaunty', 'jaunty → задорный, бодрый', 'задорный, бодрый'),
        ('well-known', 'Well-known — известный', 'известный'),
        ('a tad', 'a tad (adv.): немного', 'немного'),
        ('gist', '"gist" = суть', 'суть'),
        ('to sift', 'to sift - просеивать', 'просеивать'),
        ('jaunty2', '«jaunty» -> «задорный»', 'задорный'),
        ('jaunty3', 'русский перевод: бодрый, лихой', 'бодрый, лихой'),
        ('gist2', 'Перевод слова gist: суть', 'суть'),
        ('gist3', 'Перевод: суть', 'суть'),
        ('ratio', 'соотношение: 3:1', 'соотношение: 3:1'),
      ]) {
        h.runner = (r) async => answer;
        expect(await translate(word), {'text': expected}, reason: answer);
      }
    });

    test('without Claude the app is told, and nothing is run', () async {
      await h.start(claudeAvailable: false);
      final status = (await h.send('GET', '/api/status')).json as Map;
      expect(status['explain'], isFalse);
      expect(status['translate'], isFalse);

      final r = await h.send('POST', '/api/translate', json: {'text': 'apple'});
      expect(r.status, 503);
      expect(r.json, {'error': 'notConfigured'});
      expect(h.requests, isEmpty);
    });

    test('only a limited number of Claude processes run at once', () async {
      await h.start(parallel: 2);
      final gates = <Completer<String>>[];
      h.runner = (r) {
        final c = Completer<String>();
        gates.add(c);
        return c.future;
      };
      final replies = [
        for (final w in ['a', 'b', 'c'])
          h.send('POST', '/api/explain', json: {'word': w, 'kind': 'short'}),
      ];
      await _until(() => gates.length == 2);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(gates, hasLength(2), reason: 'the third one waits');

      gates[0].complete('one');
      await _until(() => gates.length == 3);
      gates[1].complete('two');
      gates[2].complete('three');
      final done = await Future.wait(replies);
      expect(done.map((r) => r.status), [200, 200, 200]);
    });
  });

  test(
    'backups: saved on the computer, listed newest first, read back',
    () async {
      await h.start();
      final a = await h.send(
        'PUT',
        '/api/backups/codictionary-backup-20261201-100000.json',
        text: '{"a":1}',
      );
      expect(a.status, 200);
      expect((a.json as Map)['location'], endsWith('100000.json'));
      await h.send(
        'PUT',
        '/api/backups/codictionary-backup-20261202-100000.json',
        text: '{"b":2}',
      );
      expect(
        (await h.send('PUT', '/api/backups/notes.txt', text: 'x')).status,
        404,
        reason: 'only .json backups',
      );

      final list =
          ((await h.send('GET', '/api/backups')).json as Map)['backups']
              as List;
      expect(list, hasLength(2));
      final got = await h.send(
        'GET',
        '/api/backups/${(list.first as Map)['name']}',
      );
      expect(got.status, 200);
    },
  );
}

Future<void> _until(bool Function() condition) async {
  for (var i = 0; i < 200 && !condition(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(condition(), isTrue);
}
