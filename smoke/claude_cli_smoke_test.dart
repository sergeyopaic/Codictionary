// One real request through the Claude Code CLI, the way the local server
// makes it. Not part of `flutter test` (it only runs test/); run by hand on
// a computer where `claude` is installed and signed in:
//
//   flutter test --no-pub smoke/claude_cli_smoke_test.dart
//
// Skipped when `claude` is not found.
import 'package:flutter_test/flutter_test.dart';

import '../tools/server/claude_cli.dart';

void main() {
  final cli = ClaudeCli();

  test(
    'claude -p answers in Russian',
    () async {
      final text = await cli.call(
        const ClaudeRequest(
          task: ClaudeTask.translate,
          input: 'apple',
          system: 'Ты — словарный помощник. Отвечай простым текстом.',
          prompt: 'Переведи на русский одним словом: apple',
          model: 'haiku',
        ),
      );
      expect(text, contains(RegExp('[а-яё]', caseSensitive: false)));
    },
    skip: cli.isInstalled ? false : 'claude is not installed',
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
