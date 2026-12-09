import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// What the server asks Claude to do.
enum ClaudeTask { explainShort, explainLong, translate }

/// One request to Claude: the task and the word it is about, plus the
/// prompts the server built for it.
class ClaudeRequest {
  const ClaudeRequest({
    required this.task,
    required this.input,
    required this.system,
    required this.prompt,
    required this.model,
  });

  final ClaudeTask task;
  final String input;
  final String system;
  final String prompt;
  final String model;
}

/// Why Claude gave no answer. [code] is a `ServiceFailure` name the app
/// understands; [detail] is for the server log only.
class ClaudeFailure implements Exception {
  const ClaudeFailure(this.code, [this.detail = '']);

  final String code;
  final String detail;

  @override
  String toString() => detail.isEmpty ? code : '$code: $detail';
}

/// Answers a request or throws a [ClaudeFailure].
typedef ClaudeRunner = Future<String> Function(ClaudeRequest request);

/// Runs the Claude Code CLI (`claude -p`) for each request, like Velvet:
/// the user's Claude subscription answers, no API key is needed.
class ClaudeCli {
  ClaudeCli({
    String executable = 'claude',
    this.timeout = const Duration(minutes: 2),
    this.workingDirectory,
  }) : _exe = _resolve(executable);

  final ({String path, bool shell})? _exe;
  final Duration timeout;

  /// Where `claude` runs; a neutral folder keeps project settings out.
  final String? workingDirectory;

  bool get isInstalled => _exe != null;

  Future<String> call(ClaudeRequest r) async {
    final exe = _exe;
    if (exe == null) throw const ClaudeFailure('notConfigured', 'no claude');
    final Process p;
    try {
      p = await Process.start(
        exe.path,
        [
          '-p',
          '--output-format',
          'text',
          '--tools',
          '',
          '--model',
          r.model,
          '--system-prompt',
          r.system,
        ],
        workingDirectory: workingDirectory,
        runInShell: exe.shell,
      );
    } on ProcessException catch (e) {
      throw ClaudeFailure('notConfigured', e.message);
    }
    final out = p.stdout.transform(const Utf8Decoder(allowMalformed: true));
    final err = p.stderr.transform(const Utf8Decoder(allowMalformed: true));
    final stdoutText = out.join();
    final stderrText = err.join();
    try {
      p.stdin.add(utf8.encode(r.prompt));
      await p.stdin.close();
    } catch (_) {
      // The process ended early; its exit code tells why.
    }
    final int code;
    try {
      code = await p.exitCode.timeout(timeout);
    } on TimeoutException {
      p.kill();
      throw const ClaudeFailure('timeout');
    }
    final text = (await stdoutText).trim();
    if (code != 0) {
      final all = '$text\n${await stderrText}'.trim();
      throw ClaudeFailure(_classify(all), _short(all));
    }
    if (text.isEmpty) throw const ClaudeFailure('invalidResponse', 'empty');
    return text;
  }

  static String _classify(String output) {
    final s = output.toLowerCase();
    if (s.contains('usage limit') || s.contains('limit reached')) {
      return 'quotaExceeded';
    }
    if (s.contains('rate limit') || s.contains('overloaded')) {
      return 'rateLimited';
    }
    if (s.contains('login') ||
        s.contains('log in') ||
        s.contains('authenticat') ||
        s.contains('api key')) {
      return 'unauthorized';
    }
    return 'server';
  }

  static String _short(String s) =>
      s.length <= 300 ? s : '${s.substring(0, 300)}…';

  /// Finds [name] like a shell would. On Windows a `.cmd`/`.bat` wrapper
  /// (npm installs) has to run through the shell.
  static ({String path, bool shell})? _resolve(String name) {
    final windows = Platform.isWindows;
    if (name.contains('/') || name.contains(r'\')) {
      if (!File(name).existsSync()) return null;
      final lower = name.toLowerCase();
      return (
        path: name,
        shell: windows && (lower.endsWith('.cmd') || lower.endsWith('.bat')),
      );
    }
    final dirs = (Platform.environment['PATH'] ?? '').split(
      windows ? ';' : ':',
    );
    final candidates = windows
        ? ['$name.exe', '$name.cmd', '$name.bat']
        : [name];
    for (final dir in dirs.where((d) => d.isNotEmpty)) {
      for (final c in candidates) {
        final path = '$dir${Platform.pathSeparator}$c';
        if (File(path).existsSync()) {
          return (path: path, shell: !c.endsWith('.exe') && windows);
        }
      }
    }
    return null;
  }
}

/// Stand-in for Claude (`--mock`): instant, predictable answers, for trying
/// the interface without using the subscription.
Future<String> mockClaude(ClaudeRequest r) async => switch (r.task) {
  ClaudeTask.translate => 'перевод «${r.input}»',
  ClaudeTask.explainShort =>
    'Короткое объяснение слова «${r.input}» (тестовый режим, без Claude).',
  ClaudeTask.explainLong =>
    'Подробное объяснение слова «${r.input}» (тестовый режим, без Claude).\n\n'
        'Здесь Claude расскажет о значениях, нюансах и примерах.',
};
