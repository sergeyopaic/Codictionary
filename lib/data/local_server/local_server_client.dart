import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../domain/exceptions/service_exceptions.dart';

/// What the Codictionary server on the user's computer offers.
class LocalServerStatus {
  const LocalServerStatus({required this.explain, required this.translate});

  /// Claude is available for explanations / translation.
  final bool explain;
  final bool translate;
}

/// HTTP access to the local Codictionary server (`tools/serve.dart`).
///
/// In the browser the access token travels as a cookie set by the server;
/// [token] is only needed outside the browser (tests, desktop).
class LocalServerClient {
  LocalServerClient(this.base, {http.Client? client, this.token})
    : client = client ?? http.Client();

  /// The server's root, e.g. `http://127.0.0.1:8790/`.
  final Uri base;
  final String? token;
  final http.Client client;

  static const tokenHeader = 'X-Codictionary-Token';

  Uri uri(String path) => base.resolve(path);

  Map<String, String> headers([Map<String, String> extra = const {}]) => {
    if (token != null) tokenHeader: token!,
    ...extra,
  };

  /// The server's status, or null when no Codictionary server answers at
  /// [base] (e.g. the web app is hosted elsewhere).
  Future<LocalServerStatus?> status({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    try {
      final r = await client
          .get(uri('api/status'), headers: headers())
          .timeout(timeout);
      if (r.statusCode != 200) return null;
      final json = jsonDecode(utf8.decode(r.bodyBytes));
      if (json is! Map || json['app'] != 'codictionary') return null;
      return LocalServerStatus(
        explain: json['explain'] == true,
        translate: json['translate'] == true,
      );
    } catch (_) {
      return null;
    }
  }
}

/// The text of a successful Claude answer, or the matching
/// [ServiceException] (the server reports failures as `{"error": name}`).
String claudeAnswer(http.Response response) {
  const service = 'Claude';
  Object? json;
  try {
    json = jsonDecode(utf8.decode(response.bodyBytes));
  } catch (_) {}
  if (response.statusCode == 200) {
    final text = json is Map ? json['text'] : null;
    if (text is String && text.trim().isNotEmpty) return text.trim();
    throw const ServiceException(service, ServiceFailure.invalidResponse);
  }
  final code = json is Map ? json['error'] : null;
  final failure = ServiceFailure.values.firstWhere(
    (f) => f.name == code,
    orElse: () => switch (response.statusCode) {
      401 || 403 => ServiceFailure.unauthorized,
      429 => ServiceFailure.rateLimited,
      504 => ServiceFailure.timeout,
      >= 500 => ServiceFailure.server,
      _ => ServiceFailure.rejected,
    },
  );
  throw ServiceException(
    service,
    failure,
    statusCode: response.statusCode,
    providerCode: code is String ? code : null,
  );
}
