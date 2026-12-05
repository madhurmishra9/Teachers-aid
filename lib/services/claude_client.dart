// Minimal Claude Messages API client (raw HTTPS – there is no official Dart
// SDK). Used for reading question papers / answer keys, grading answer sheets
// and generating question papers.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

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

const effortLevels = ['low', 'medium', 'high', 'xhigh', 'max'];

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
          'No Claude API key set. Add one in Settings → AI grading.');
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

    var attempt = 0;
    while (true) {
      attempt++;
      try {
        return await _send(body);
      } on AiException catch (e) {
        if (!e.retryable || attempt >= maxAttempts) rethrow;
        final wait = Duration(
            milliseconds:
                (1000 * pow(2, attempt - 1)).toInt() + Random().nextInt(750));
        await Future.delayed(wait);
      } on SocketException catch (e) {
        if (attempt >= maxAttempts) {
          throw AiException('Network error: ${e.message}');
        }
        await Future.delayed(Duration(seconds: 2 * attempt));
      } on TimeoutException {
        if (attempt >= maxAttempts) {
          throw AiException('The request timed out.');
        }
      } on http.ClientException catch (e) {
        if (attempt >= maxAttempts) {
          throw AiException('Network error: ${e.message}');
        }
        await Future.delayed(Duration(seconds: 2 * attempt));
      }
    }
  }

  Future<Map<String, dynamic>> _send(String body) async {
    final res = await _http
        .post(
          Uri.parse(_endpoint),
          headers: {
            'content-type': 'application/json',
            'x-api-key': apiKey.trim(),
            'anthropic-version': _apiVersion,
            if (_supportsServerFallback)
              'anthropic-beta': 'server-side-fallback-2026-07-01',
          },
          body: body,
        )
        .timeout(const Duration(minutes: 10));

    final text = utf8.decode(res.bodyBytes);
    if (res.statusCode != 200) {
      String msg = text;
      try {
        msg = jsonDecode(text)['error']['message'] ?? text;
      } catch (_) {}
      final retryable = res.statusCode == 429 ||
          res.statusCode == 529 ||
          res.statusCode >= 500;
      if (res.statusCode == 401) {
        msg = 'The Claude API key was rejected. Check it in Settings.';
      }
      throw AiException('Claude API error ${res.statusCode}: $msg',
          status: res.statusCode, retryable: retryable);
    }

    final json = jsonDecode(text) as Map<String, dynamic>;
    final stop = json['stop_reason'];
    if (stop == 'refusal') {
      throw AiException('The model declined to process this page.');
    }
    if (stop == 'max_tokens') {
      throw AiException(
          'The answer was cut off (too long). Try fewer pages per request.',
          retryable: false);
    }
    final out = StringBuffer();
    for (final block in (json['content'] as List)) {
      if (block['type'] == 'text') out.write(block['text']);
    }
    try {
      return Map<String, dynamic>.from(jsonDecode(out.toString()));
    } catch (_) {
      throw AiException('Could not read the model response as JSON.',
          retryable: true);
    }
  }
}

