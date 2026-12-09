import 'dart:convert';

import '../../domain/exceptions/service_exceptions.dart';
import '../../domain/services/translator.dart';
import '../../domain/services/word_explainer.dart';
import '../remote/service_call.dart';
import 'local_server_client.dart';

/// Explanations written by Claude through the local server.
class ClaudeExplainer implements WordExplainer {
  ClaudeExplainer(
    this._server, {
    required this.isAvailable,
    this.timeout = const Duration(minutes: 3),
    this.retry = const RetryPolicy(maxAttempts: 2),
    Sleep? sleep,
  }) : _sleep = sleep ?? Future<void>.delayed;

  final LocalServerClient _server;
  @override
  final bool isAvailable;
  final Duration timeout;
  final RetryPolicy retry;
  final Sleep _sleep;

  @override
  Future<String> explainShort(String word) => _explain(word, 'short');

  @override
  Future<String> explainLong(String word) => _explain(word, 'long');

  Future<String> _explain(String word, String kind) async {
    if (!isAvailable) {
      throw const ServiceException('Claude', ServiceFailure.notConfigured);
    }
    return callService(
      service: 'Claude',
      timeout: timeout,
      retry: retry,
      sleep: _sleep,
      send: () => _server.client.post(
        _server.uri('api/explain'),
        headers: _server.headers({'Content-Type': 'application/json'}),
        body: jsonEncode({'word': word, 'kind': kind}),
      ),
      handle: claudeAnswer,
    );
  }
}

/// EN → RU translation by Claude through the local server.
class ClaudeTranslator implements Translator {
  ClaudeTranslator(
    this._server, {
    required this.isAvailable,
    this.timeout = const Duration(seconds: 90),
    this.retry = const RetryPolicy(maxAttempts: 2),
    Sleep? sleep,
  }) : _sleep = sleep ?? Future<void>.delayed;

  final LocalServerClient _server;
  @override
  final bool isAvailable;
  final Duration timeout;
  final RetryPolicy retry;
  final Sleep _sleep;

  @override
  Future<String> translateToRu(String text) async {
    if (!isAvailable) {
      throw const ServiceException('Claude', ServiceFailure.notConfigured);
    }
    return callService(
      service: 'Claude',
      timeout: timeout,
      retry: retry,
      sleep: _sleep,
      send: () => _server.client.post(
        _server.uri('api/translate'),
        headers: _server.headers({'Content-Type': 'application/json'}),
        body: jsonEncode({'text': text}),
      ),
      handle: claudeAnswer,
    );
  }
}
