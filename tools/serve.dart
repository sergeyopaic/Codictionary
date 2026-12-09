// Runs Codictionary from this computer, like Velvet: the web app, the
// dictionary (in local_data/) and Claude through the Claude Code CLI.
//
//   flutter build web --release --no-pub     (once, and after app changes)
//   dart tools/serve.dart                    http://127.0.0.1:8790
//   dart tools/serve.dart --lan              also a link for a phone on Wi-Fi
//   dart tools/serve.dart --mock             without Claude, to try the UI
//
// Options: --port N, --data DIR, --web DIR, --open (open the browser),
// --claude PATH (or CLAUDE_BIN), --model-explain M, --model-translate M.
import 'dart:async';
import 'dart:io';

import 'server/claude_cli.dart';
import 'server/local_server.dart';

Future<void> main(List<String> args) async {
  final opts = _parse(args);
  if (opts == null) {
    stderr.writeln(_usage);
    exit(64);
  }

  final root = File.fromUri(Platform.script).parent.parent.path;
  final sep = Platform.pathSeparator;
  final web = Directory(opts['web'] ?? '$root${sep}build${sep}web');
  final data = Directory(opts['data'] ?? '$root${sep}local_data');
  if (!File('${web.path}${sep}index.html').existsSync()) {
    stderr.writeln(
      'No web build in ${web.path}.\n'
      'Build it first: flutter build web --release --no-pub',
    );
    exit(1);
  }
  await data.create(recursive: true);

  final tokenFile = File('${data.path}${sep}token.txt');
  if (!tokenFile.existsSync()) {
    tokenFile.writeAsStringSync(LocalServer.newToken());
  }
  final token = tokenFile.readAsStringSync().trim();

  final mock = opts.containsKey('mock');
  final cli = ClaudeCli(
    executable:
        opts['claude'] ?? Platform.environment['CLAUDE_BIN'] ?? 'claude',
    workingDirectory: data.path,
  );
  if (!mock && !cli.isInstalled) {
    stderr.writeln(
      'Claude Code CLI (claude) was not found: explanations and translation '
      'are off. Install it and sign in, or pass --claude PATH.',
    );
  }

  final lan = opts.containsKey('lan');
  final port = int.tryParse(opts['port'] ?? '') ?? 8790;
  final server = LocalServer(
    webDir: web,
    dataDir: data,
    token: token,
    claude: mock ? mockClaude : cli.call,
    claudeAvailable: mock || cli.isInstalled,
    mock: mock,
    explainModel: opts['model-explain'] ?? 'sonnet',
    translateModel: opts['model-translate'] ?? 'sonnet',
    log: (line) => stdout.writeln('[${_time()}] $line'),
  );
  final HttpServer http;
  try {
    http = await server.start(
      address: lan ? InternetAddress.anyIPv4 : InternetAddress.loopbackIPv4,
      port: port,
    );
  } on SocketException catch (e) {
    stderr.writeln('Could not listen on port $port: ${e.message}');
    exit(1);
  }

  final local = 'http://127.0.0.1:${http.port}/?t=$token';
  stdout.writeln('Codictionary is running${mock ? ' (mock, no Claude)' : ''}.');
  stdout.writeln('  Data:     ${data.path}');
  stdout.writeln('  Computer: $local');
  if (lan) {
    for (final ip in await _lanAddresses()) {
      stdout.writeln('  Phone:    http://$ip:${http.port}/?t=$token');
    }
    stdout.writeln(
      '  The phone must be on the same Wi-Fi. Anyone with the link can open '
      'your dictionary.',
    );
  }
  stdout.writeln('Press Ctrl+C to stop.');
  if (opts.containsKey('open')) await _openBrowser(local);

  late final StreamSubscription<ProcessSignal> sub;
  sub = ProcessSignal.sigint.watch().listen((_) async {
    stdout.writeln('Stopping…');
    await server.close();
    await sub.cancel();
    exit(0);
  });
}

const _usage =
    'usage: dart tools/serve.dart [--lan] [--mock] [--open] [--port N] '
    '[--data DIR] [--web DIR] [--claude PATH] [--model-explain M] '
    '[--model-translate M]';

const _flags = {'lan', 'mock', 'open'};
const _values = {
  'port',
  'data',
  'web',
  'claude',
  'model-explain',
  'model-translate',
};

Map<String, String>? _parse(List<String> args) {
  final out = <String, String>{};
  for (var i = 0; i < args.length; i++) {
    final a = args[i];
    if (!a.startsWith('--')) return null;
    final name = a.substring(2);
    if (_flags.contains(name)) {
      out[name] = '';
    } else if (_values.contains(name) && i + 1 < args.length) {
      out[name] = args[++i];
    } else {
      return null;
    }
  }
  return out;
}

Future<List<String>> _lanAddresses() async {
  final ips = <String>[];
  for (final nic in await NetworkInterface.list(
    type: InternetAddressType.IPv4,
  )) {
    for (final a in nic.addresses) {
      if (!a.isLoopback && !a.isLinkLocal) ips.add(a.address);
    }
  }
  // Home networks first.
  ips.sort(
    (a, b) => (b.startsWith('192.168.') ? 1 : 0).compareTo(
      a.startsWith('192.168.') ? 1 : 0,
    ),
  );
  return ips;
}

Future<void> _openBrowser(String url) async {
  try {
    if (Platform.isWindows) {
      await Process.run('rundll32', ['url.dll,FileProtocolHandler', url]);
    } else if (Platform.isMacOS) {
      await Process.run('open', [url]);
    } else {
      await Process.run('xdg-open', [url]);
    }
  } catch (_) {
    stdout.writeln('Open the link above in a browser.');
  }
}

String _time() {
  String two(int n) => n.toString().padLeft(2, '0');
  final t = DateTime.now();
  return '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
}
