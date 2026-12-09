import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'claude_cli.dart';

/// Codictionary's local server, in the spirit of Velvet: it runs on the
/// user's computer, serves the web build, keeps the dictionary in a folder
/// there (shared by every device that opens it) and asks Claude through the
/// Claude Code CLI for explanations and translations.
///
/// Every request needs the access token: as `?t=` in the first link (it is
/// then kept in a cookie), as a cookie, or in the `X-Codictionary-Token`
/// header.
class LocalServer {
  LocalServer({
    required this.webDir,
    required this.dataDir,
    required this.token,
    required this.claude,
    required this.claudeAvailable,
    this.mock = false,
    this.explainModel = 'sonnet',
    this.translateModel = 'sonnet',
    int maxParallelClaude = 2,
    void Function(String line)? log,
  }) : _log = log ?? ((_) {}),
       _claudeSlots = _Slots(maxParallelClaude);

  /// The Flutter web build (`build/web`).
  final Directory webDir;

  /// Where the dictionary, settings and backups are stored.
  final Directory dataDir;
  final String token;
  final ClaudeRunner claude;

  /// False when `claude` is not installed: the app then runs in local mode.
  final bool claudeAvailable;
  final bool mock;
  final String explainModel;
  final String translateModel;

  final void Function(String line) _log;
  final _Slots _claudeSlots;
  final _translations = <String, String>{};
  final _writes = <String, Future<void>>{};

  static const cookieName = 'codictionary_token';
  static const tokenHeader = 'x-codictionary-token';

  Directory get storeDir => Directory(_join(dataDir.path, 'store'));
  Directory get backupDir => Directory(_join(dataDir.path, 'backups'));

  HttpServer? _server;

  Future<HttpServer> start({
    required InternetAddress address,
    int port = 0,
  }) async {
    await storeDir.create(recursive: true);
    await backupDir.create(recursive: true);
    final server = await HttpServer.bind(address, port);
    _server = server;
    server.listen((request) async {
      try {
        await _handle(request);
      } catch (e) {
        _log('error: ${request.method} ${request.uri.path}: $e');
        try {
          request.response.statusCode = HttpStatus.internalServerError;
          await request.response.close();
        } catch (_) {}
      }
    });
    return server;
  }

  Future<void> close() async => _server?.close(force: true);

  // ---------------------------------------------------------------------------
  // Routing

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    res.headers.set('Cache-Control', 'no-cache');
    res.headers.set('X-Content-Type-Options', 'nosniff');
    res.headers.set('Referrer-Policy', 'no-referrer');

    final path = req.uri.path;
    final queryToken = req.uri.queryParameters['t'];
    final authorized = _authorized(req);

    // First visit with the link: remember the token and drop it from the URL.
    if (!path.startsWith('/api/') &&
        req.method == 'GET' &&
        queryToken != null &&
        _sameToken(queryToken)) {
      res.cookies.add(
        Cookie(cookieName, token)
          ..httpOnly = true
          ..path = '/'
          ..maxAge = 60 * 60 * 24 * 365
          ..sameSite = SameSite.strict,
      );
      final rest = Map.of(req.uri.queryParameters)..remove('t');
      final target = req.uri.replace(
        queryParameters: rest.isEmpty ? null : rest,
      );
      res.statusCode = HttpStatus.found;
      res.headers.set('Location', rest.isEmpty ? target.path : '$target');
      await res.close();
      return;
    }

    if (!authorized) {
      if (path.startsWith('/api/')) {
        return _json(res, HttpStatus.unauthorized, {'error': 'unauthorized'});
      }
      res.statusCode = HttpStatus.unauthorized;
      res.headers.contentType = ContentType.html;
      res.write(_loginPage);
      await res.close();
      return;
    }

    final segments = req.uri.pathSegments;
    if (segments.isNotEmpty && segments.first == 'api') {
      return _api(req, segments.sublist(1));
    }
    if (req.method != 'GET' && req.method != 'HEAD') {
      return _json(res, HttpStatus.methodNotAllowed, {'error': 'rejected'});
    }
    return _static(req, segments);
  }

  bool _authorized(HttpRequest req) {
    final header = req.headers.value(tokenHeader);
    if (header != null && _sameToken(header)) return true;
    for (final c in req.cookies) {
      if (c.name == cookieName && _sameToken(c.value)) return true;
    }
    return false;
  }

  /// Compares in constant time.
  bool _sameToken(String other) {
    if (other.length != token.length) return false;
    var diff = 0;
    for (var i = 0; i < token.length; i++) {
      diff |= token.codeUnitAt(i) ^ other.codeUnitAt(i);
    }
    return diff == 0;
  }

  Future<void> _api(HttpRequest req, List<String> s) async {
    final res = req.response;
    final m = req.method;
    switch (s) {
      case ['status'] when m == 'GET':
        return _json(res, HttpStatus.ok, {
          'app': 'codictionary',
          'version': 1,
          'explain': claudeAvailable,
          'translate': claudeAvailable,
          'mock': mock,
        });
      case ['storage', final key] when _validKey(key):
        if (m == 'GET') return _readFile(res, File(_join(storeDir.path, key)));
        if (m == 'PUT') {
          return _writeFile(req, File(_join(storeDir.path, key)), null);
        }
      case ['backups'] when m == 'GET':
        return _listBackups(res);
      case ['backups', final name]
          when _validKey(name) && name.endsWith('.json'):
        final file = File(_join(backupDir.path, name));
        if (m == 'GET') return _readFile(res, file);
        if (m == 'PUT') return _writeFile(req, file, file.path);
      case ['explain'] when m == 'POST':
        return _explain(req);
      case ['translate'] when m == 'POST':
        return _translate(req);
    }
    return _json(res, HttpStatus.notFound, {'error': 'rejected'});
  }

  // ---------------------------------------------------------------------------
  // Files

  static final _keyPattern = RegExp(r'^[A-Za-z0-9_][A-Za-z0-9_.\-]{0,159}$');

  static bool _validKey(String key) =>
      _keyPattern.hasMatch(key) && !key.contains('..');

  Future<void> _readFile(HttpResponse res, File file) async {
    if (!await file.exists()) {
      return _json(res, HttpStatus.notFound, {'error': 'missing'});
    }
    res.headers.contentType = ContentType('text', 'plain', charset: 'utf-8');
    res.add(await file.readAsBytes());
    await res.close();
  }

  /// Replaces [file] atomically (temp file + rename), one write per file at
  /// a time, so a crash leaves either the old or the new contents.
  Future<void> _writeFile(HttpRequest req, File file, String? location) async {
    final List<int> body;
    try {
      body = await _readBody(req, 50 * 1024 * 1024);
    } on _TooLarge {
      return _json(req.response, HttpStatus.requestEntityTooLarge, {
        'error': 'tooLarge',
      });
    }
    try {
      utf8.decode(body);
    } on FormatException {
      return _json(req.response, HttpStatus.badRequest, {'error': 'rejected'});
    }
    final previous = _writes[file.path] ?? Future<void>.value();
    final done = previous.then((_) async {
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsBytes(body, flush: true);
      await tmp.rename(file.path);
    });
    _writes[file.path] = done.catchError((_) {});
    try {
      await done;
    } on FileSystemException catch (e) {
      _log('write failed: ${file.path}: ${e.message}');
      return _json(req.response, HttpStatus.insufficientStorage, {
        'error': 'writeFailed',
      });
    }
    return _json(req.response, HttpStatus.ok, {
      'saved': true,
      if (location != null) 'location': location,
    });
  }

  Future<void> _listBackups(HttpResponse res) async {
    final files = <Map<String, Object>>[];
    await for (final e in backupDir.list()) {
      final name = e.uri.pathSegments.last;
      if (e is! File || !name.endsWith('.json')) continue;
      files.add({
        'name': name,
        'location': e.path,
        'modified': (await e.lastModified()).toUtc().toIso8601String(),
      });
    }
    files.sort((a, b) {
      final byTime = (b['modified'] as String).compareTo(
        a['modified'] as String,
      );
      return byTime != 0
          ? byTime
          : (b['name'] as String).compareTo(a['name'] as String);
    });
    return _json(res, HttpStatus.ok, {'backups': files});
  }

  // ---------------------------------------------------------------------------
  // Claude

  static const _system =
      'Ты — Коди, словарный помощник в приложении Codictionary для '
      'изучения английских слов. Отвечай простым текстом, без Markdown и '
      'без символов * и #.';

  Future<void> _explain(HttpRequest req) async {
    final input = await _jsonBody(req);
    final word = _cleanInput(input?['word']);
    final kind = input?['kind'];
    if (word == null || (kind != 'short' && kind != 'long')) {
      return _json(req.response, HttpStatus.badRequest, {'error': 'rejected'});
    }
    final long = kind == 'long';
    final prompt = long
        ? 'Дай подробное, структурированное объяснение английского слова '
              "'$word' на русском языке: основные значения и оттенки, "
              'регистр и нюансы, частые сочетания, 3–4 кратких практических '
              'примера, типичные ошибки и ловушки. Обязательно добавь '
              'раздел «Синонимы»: три близких по смыслу английских слова. '
              "Для каждого объясни, чем '$word' от него отличается "
              '(оттенок значения, сила, регистр, сочетаемость), в каких '
              'случаях лучше выбрать одно слово, а в каких другое, и дай по '
              'короткому примеру. Антонимы можно упомянуть одной строкой. '
              'Делай абзацы короткими, для списков используй дефис. '
              'Ответ только на русском.'
        : 'Дай короткое, ёмкое объяснение английского слова '
              "'$word' на русском языке: значение, 1–2 простых примера, "
              'типичное употребление или нюанс. Примерно в 3 раза короче '
              'подробного объяснения. Ответ только на русском.';
    return _askClaude(
      req.response,
      ClaudeRequest(
        task: long ? ClaudeTask.explainLong : ClaudeTask.explainShort,
        input: word,
        system: _system,
        prompt: prompt,
        model: explainModel,
      ),
      clean: (t) => t.replaceAll('**', '').trim(),
    );
  }

  Future<void> _translate(HttpRequest req) async {
    final input = await _jsonBody(req);
    final text = _cleanInput(input?['text']);
    if (text == null) {
      return _json(req.response, HttpStatus.badRequest, {'error': 'rejected'});
    }
    final key = text.toLowerCase();
    final cached = _translations[key];
    if (cached != null) {
      return _json(req.response, HttpStatus.ok, {'text': cached});
    }
    return _askClaude(
      req.response,
      ClaudeRequest(
        task: ClaudeTask.translate,
        input: text,
        system: _system,
        // The word goes on its own line first: at the end of a sentence
        // the model sometimes missed it and asked for a word instead.
        prompt:
            'Слово или фраза на английском: $text\n\n'
            'Переведи на русский. Ответь одной строкой: только русский '
            'перевод, без английского слова, пояснений и кавычек. Если '
            'частых значений несколько, дай одно или два через запятую, не '
            'больше. Пример: на «apple» ответ — яблоко',
        model: translateModel,
      ),
      clean: _cleanTranslation,
      remember: (t) => _translations[key] = t,
    );
  }

  Future<void> _askClaude(
    HttpResponse res,
    ClaudeRequest request, {
    required String Function(String) clean,
    void Function(String)? remember,
  }) async {
    if (!claudeAvailable) {
      return _json(res, HttpStatus.serviceUnavailable, {
        'error': 'notConfigured',
      });
    }
    final started = DateTime.now();
    try {
      final text = clean(await _claudeSlots.run(() => claude(request)));
      if (text.isEmpty) throw const ClaudeFailure('invalidResponse', 'empty');
      remember?.call(text);
      final ms = DateTime.now().difference(started).inMilliseconds;
      _log('${request.task.name} "${request.input}": ok in ${ms}ms');
      return _json(res, HttpStatus.ok, {'text': text});
    } on ClaudeFailure catch (e) {
      _log('${request.task.name} "${request.input}": failed ($e)');
      final status = switch (e.code) {
        'notConfigured' => HttpStatus.serviceUnavailable,
        'timeout' => HttpStatus.gatewayTimeout,
        'quotaExceeded' || 'rateLimited' => HttpStatus.tooManyRequests,
        _ => HttpStatus.badGateway,
      };
      return _json(res, status, {'error': e.code});
    }
  }

  static String? _cleanInput(Object? v) {
    if (v is! String) return null;
    final s = v.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (s.isEmpty || s.length > 200) return null;
    return s;
  }

  // Text before a separator, then a Russian translation: "jaunty → задорный",
  // "Well-known — известный", "a tad (adv.): немного". The text before it
  // has no Russian letters; a hyphen counts only with spaces around it, so
  // "кто-то" and "well-known" are never split.
  static final _echo = RegExp(
    r'^[^а-яёА-ЯЁ]*?(?:\s*(?:→|⇒|=>|->|:|=)\s*|\s*[—–]\s*|\s+-\s+)'
    r'(?=[«"“„]?[а-яёА-ЯЁ])',
  );

  // A label before the translation: "Перевод: …", "Русский перевод: …",
  // "Перевод слова gist: …".
  static final _label = RegExp(r'^[^:]{0,40}[Пп]еревод[^:]{0,40}:\s*');

  static String _cleanTranslation(String raw) {
    // Claude sometimes repeats the English word, on its own line or before
    // the translation: take the first Russian line, without the echo.
    final lines = raw
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty);
    // No Russian at all is not a translation: answer empty, which the
    // caller reports as invalidResponse rather than filling in English.
    final line = lines.firstWhere(
      RegExp('[а-яёА-ЯЁ]').hasMatch,
      orElse: () => '',
    );
    // Drop a final full stop and quotes that wrap the whole answer:
    // «Яблоко». and "яблоко." become the bare word; quotes inside stay.
    const pairs = {'«': '»', '"': '"', '“': '”', '„': '“', "'": "'"};
    String trimEnd(String s) => s.replaceAll(RegExp(r'[.\s]+$'), '').trim();
    var t = trimEnd(line.replaceAll('**', ''));
    t = t.replaceFirst(_label, '').replaceFirst(_echo, '');
    while (t.length >= 2 && pairs[t[0]] == t[t.length - 1]) {
      t = trimEnd(t.substring(1, t.length - 1));
    }
    return t;
  }

  // ---------------------------------------------------------------------------
  // Web build

  static const _types = {
    'html': 'text/html; charset=utf-8',
    'js': 'text/javascript; charset=utf-8',
    'mjs': 'text/javascript; charset=utf-8',
    'json': 'application/json; charset=utf-8',
    'css': 'text/css; charset=utf-8',
    'wasm': 'application/wasm',
    'png': 'image/png',
    'jpg': 'image/jpeg',
    'jpeg': 'image/jpeg',
    'gif': 'image/gif',
    'svg': 'image/svg+xml',
    'ico': 'image/x-icon',
    'webp': 'image/webp',
    'ttf': 'font/ttf',
    'otf': 'font/otf',
    'woff': 'font/woff',
    'woff2': 'font/woff2',
    'txt': 'text/plain; charset=utf-8',
  };

  /// Keys never leave the computer: whatever `.env` the build bundled, the
  /// app served from here gets an empty one (it uses this server instead).
  static const _emptyEnv = 'OPENAI_API_KEY=\nDEEPL_API_KEY=\n';

  Future<void> _static(HttpRequest req, List<String> segments) async {
    final res = req.response;
    final parts = segments.where((p) => p.isNotEmpty).toList();
    if (parts.any(
      (p) => p == '.' || p == '..' || p.contains(RegExp(r'[\\:\x00]')),
    )) {
      return _json(res, HttpStatus.badRequest, {'error': 'rejected'});
    }
    if (parts.length == 2 && parts[0] == 'assets' && parts[1] == '.env') {
      res.headers.contentType = ContentType('text', 'plain', charset: 'utf-8');
      res.write(_emptyEnv);
      await res.close();
      return;
    }
    final rel = parts.isEmpty ? ['index.html'] : parts;
    final file = File(_join(webDir.path, rel.join(Platform.pathSeparator)));
    final root = webDir.absolute.path;
    if (!file.absolute.path.startsWith(root) || !await file.exists()) {
      res.statusCode = HttpStatus.notFound;
      await res.close();
      return;
    }
    final name = rel.last;
    final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
    res.headers.set('Content-Type', _types[ext] ?? 'application/octet-stream');
    if (req.method == 'HEAD') {
      await res.close();
      return;
    }
    await res.addStream(file.openRead());
    await res.close();
  }

  static const _loginPage = '''<!doctype html>
<html lang="ru"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Codictionary</title></head>
<body style="font-family:system-ui,sans-serif;max-width:32rem;margin:3rem auto;padding:0 1rem;line-height:1.5">
<h1>Codictionary</h1>
<p>Откройте ссылку, которую напечатал сервер в окне на компьютере
(она заканчивается на <code>?t=…</code>).</p>
<p lang="en">Open the link printed by the server on the computer
(it ends with <code>?t=…</code>).</p>
</body></html>''';

  // ---------------------------------------------------------------------------
  // Helpers

  static String _join(String a, String b) => a.endsWith(Platform.pathSeparator)
      ? '$a$b'
      : '$a${Platform.pathSeparator}$b';

  Future<Map<String, Object?>?> _jsonBody(HttpRequest req) async {
    try {
      final body = await _readBody(req, 64 * 1024);
      final v = jsonDecode(utf8.decode(body));
      return v is Map<String, Object?> ? v : null;
    } catch (_) {
      return null;
    }
  }

  static Future<List<int>> _readBody(HttpRequest req, int limit) async {
    final out = BytesBuilder(copy: false);
    await for (final chunk in req) {
      out.add(chunk);
      if (out.length > limit) throw _TooLarge();
    }
    return out.takeBytes();
  }

  static Future<void> _json(HttpResponse res, int status, Object body) async {
    res.statusCode = status;
    res.headers.contentType = ContentType.json;
    res.add(utf8.encode(jsonEncode(body)));
    await res.close();
  }

  /// A random access token (hex).
  static String newToken() {
    final r = Random.secure();
    return List.generate(
      24,
      (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }
}

class _TooLarge implements Exception {}

/// Limits how many `claude` processes run at once; the rest wait their turn.
class _Slots {
  _Slots(this.max);

  final int max;
  var _running = 0;
  final _waiting = <Completer<void>>[];

  Future<T> run<T>(Future<T> Function() task) async {
    if (_running >= max) {
      final turn = Completer<void>();
      _waiting.add(turn);
      await turn.future;
    }
    _running++;
    try {
      return await task();
    } finally {
      _running--;
      if (_waiting.isNotEmpty) _waiting.removeAt(0).complete();
    }
  }
}
