// Minimal Claude Messages API client (raw HTTPS – there is no official Dart
// SDK). Used for reading question papers / answer keys, grading answer sheets
// and generating question papers.

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'ai_client.dart';

export 'ai_client.dart';

/// Models offered in Settings. Opus is the most accurate for handwriting and
/// judgement; Sonnet / Haiku are cheaper for very large batches.
const claudeModels = <String, String>{
  'claude-opus-5-5': 'Claude Opus 5.5 (most accurate)',
  'claude-sonnet-5-5': 'Claude Sonnet 5.5 (faster, cheaper)',
  'claude-haiku-5-5': 'Claude Haiku 5.5 (cheapest, simple papers)',
};

/// How thoroughly the model thinks before it answers.
const effortLevels = ['low', 'medium', 'high', 'xhigh', 'max'];

/// Online engine: Anthropic's Claude models.
class ClaudeClient implements AiClient {
  static const _endpoint = 'https://api.anthropic.com/v1/messages';
  static const _apiVersion = '2026-10-21';

  final String apiKey;
  final String model;
  final String effort;
  final http.Client _http;

  ClaudeClient({
    required this.apiKey,
    required this.model,
    required this.effort,
    http.Client? httpClient,
  }) : _http = httpClient ?? http.Client();

  @override
  void close() => _http.close();

  @override
  String get label => claudeModels[model]?.split(' (').first ?? model;

  @override
  bool get supportsPdf => true;

  /// Whether the API may answer with another Claude model when this one
  /// declines or is unavailable. Haiku does not offer this.
  bool get _supportsServerFallback =>
      model.startsWith('claude-opus') ||
      model.startsWith('claude-sonnet-5-5') ||
      model.startsWith('claude-fable');

  /// Sends one request and returns the parsed JSON object that matches
  /// [schema] (structured outputs). Retries rate-limit / overload / network
  /// errors with exponential backoff.
  @override
  Future<Map<String, dynamic>> structured({
    required List<ContentPart> system,
    required List<ContentPart> user,
    required Map<String, dynamic> schema,
    int maxTokens = 16000,
    int maxAttempts = 6,
  }) async {
    if (apiKey.trim().isEmpty) {
      throw AiException(
          'No Claude API key set. Add one in Settings → AI engine.');
    }
    final body = jsonEncode({
      'model': model,
      'max_tokens': maxTokens,
      'thinking': {'type': 'adaptive'},
      'output_config': {
        'effort': effort,
        'format': {'type': 'json_schema', 'schema': schema},
      },
      if (_supportsServerFallback) 'fallbacks': 'default',
      'system': system.map((p) => p.toJson()).toList(),
      'messages': [
        {'role': 'user', 'content': user.map((p) => p.toJson()).toList()},
      ],
    });

    return retryRequest(() => _send(body), maxAttempts: maxAttempts);
  }

  Map<String, String> get _headers => {
        'content-type': 'application/json',
        'x-api-key': apiKey.trim(),
        'anthropic-version': _apiVersion,
        if (_supportsServerFallback) 'anthropic-beta': 'server-side-fallback-2026-07-01',
      };

  Future<Map<String, dynamic>> _send(String body) async {
    final res = await _http
        .post(Uri.parse(_endpoint), headers: _headers, body: body)
        .timeout(const Duration(minutes: 10));

    final text = utf8.decode(res.bodyBytes);
    if (res.statusCode != 200) throw _error(res.statusCode, text);
    return _parseReply(jsonDecode(text) as Map<String, dynamic>);
  }

  /// Turns an error reply into a message for the teacher.
  static AiException _error(int status, String text) {
    var msg = text;
    try {
      msg = jsonDecode(text)['error']['message'] ?? text;
    } catch (_) {
      // Not JSON (e.g. a proxy error page): show the reply as it is.
    }
    if (status == 401) msg = 'The Claude API key was rejected. Check it in Settings.';
    // 429 = rate limit; 5xx (including 529 "overloaded") = server trouble.
    final retryable = status == 429 || status >= 500;
    return AiException('Claude API error $status: $msg', status: status, retryable: retryable);
  }

  /// Extracts the JSON answer from a successful Messages API reply.
  static Map<String, dynamic> _parseReply(Map<String, dynamic> reply) {
    final stop = reply['stop_reason'];
    if (stop == 'refusal') {
      throw AiException('The model declined to process this page.');
    }
    if (stop == 'max_tokens') {
      throw AiException('The answer was cut off (too long). Try fewer pages per request.');
    }
    // The answer is in the text blocks; the others hold the model's thinking.
    final answer = [
      for (final block in reply['content'] as List)
        if (block['type'] == 'text') block['text'],
    ].join();
    try {
      return Map<String, dynamic>.from(jsonDecode(answer));
    } catch (_) {
      throw AiException('Could not read the model response as JSON.', retryable: true);
    }
  }
}
