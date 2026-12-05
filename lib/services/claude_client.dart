// Minimal Claude Messages API client (raw HTTPS – there is no official Dart
// SDK). Used for reading question papers / answer keys, grading answer sheets
// and generating question papers.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;

class ClaudeException implements Exception {
  final String message;
  final int? status;
  final bool retryable;
  ClaudeException(this.message, {this.status, this.retryable = false});
  @override
  String toString() => message;
}

/// Models offered in Settings. Opus is the most accurate for handwriting and
/// judgement; Sonnet / Haiku are cheaper for very large batches.
const claudeModels = <String, String>{
  'claude-opus-5-5': 'Claude Opus 5.5 (most accurate)',
  'claude-sonnet-5-5': 'Claude Sonnet 5.5 (faster, cheaper)',
  'claude-haiku-5-5': 'Claude Haiku 5.5 (cheapest, simple papers)',
};

const effortLevels = ['low', 'medium', 'high', 'xhigh', 'max'];

/// One piece of user content: text, an image or a PDF.
class ContentPart {
  final String? text;
  final Uint8List? bytes;
  final String? mediaType; // image/jpeg, image/png, application/pdf…
  final bool cache; // put a cache breakpoint after this block

  ContentPart.text(this.text, {this.cache = false})
      : bytes = null,
        mediaType = null;
  ContentPart.file(this.bytes, this.mediaType, {this.cache = false}) : text = null;

  Map<String, dynamic> toJson() {
    final Map<String, dynamic> block;
    if (text != null) {
      block = {'type': 'text', 'text': text};
    } else if (mediaType == 'application/pdf') {
      block = {
        'type': 'document',
        'source': {
          'type': 'base64',
          'media_type': 'application/pdf',
          'data': base64Encode(bytes!),
        },
      };
    } else {
      block = {
        'type': 'image',
        'source': {
          'type': 'base64',
          'media_type': mediaType,
          'data': base64Encode(bytes!),
        },
      };
    }
    if (cache) block['cache_control'] = {'type': 'ephemeral'};
    return block;
  }
}

class ClaudeClient {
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

  void close() => _http.close();

  bool get _supportsServerFallback =>
      model.startsWith('claude-opus') ||
      model.startsWith('claude-sonnet-5-5') ||
      model.startsWith('claude-fable');

  /// Sends one request and returns the parsed JSON object that matches
  /// [schema] (structured outputs). Retries rate-limit / overload / network
  /// errors with exponential backoff.
  Future<Map<String, dynamic>> structured({
    required List<ContentPart> system,
    required List<ContentPart> user,
    required Map<String, dynamic> schema,
    int maxTokens = 16000,
    int maxAttempts = 6,
  }) async {
    if (apiKey.trim().isEmpty) {
      throw ClaudeException(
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
      } on ClaudeException catch (e) {
        if (!e.retryable || attempt >= maxAttempts) rethrow;
        final wait = Duration(
            milliseconds:
                (1000 * pow(2, attempt - 1)).toInt() + Random().nextInt(750));
        await Future.delayed(wait);
      } on SocketException catch (e) {
        if (attempt >= maxAttempts) {
          throw ClaudeException('Network error: ${e.message}');
        }
        await Future.delayed(Duration(seconds: 2 * attempt));
      } on TimeoutException {
        if (attempt >= maxAttempts) {
          throw ClaudeException('The request timed out.');
        }
      } on http.ClientException catch (e) {
        if (attempt >= maxAttempts) {
          throw ClaudeException('Network error: ${e.message}');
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
      throw ClaudeException('Claude API error ${res.statusCode}: $msg',
          status: res.statusCode, retryable: retryable);
    }

    final json = jsonDecode(text) as Map<String, dynamic>;
    final stop = json['stop_reason'];
    if (stop == 'refusal') {
      throw ClaudeException('The model declined to process this page.');
    }
    if (stop == 'max_tokens') {
      throw ClaudeException(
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
      throw ClaudeException('Could not read the model response as JSON.',
          retryable: true);
    }
  }
}

// ---------------------------------------------------------------------------
// Image helpers
// ---------------------------------------------------------------------------

String mediaTypeFor(String fileName) {
  final n = fileName.toLowerCase();
  if (n.endsWith('.pdf')) return 'application/pdf';
  if (n.endsWith('.png')) return 'image/png';
  if (n.endsWith('.webp')) return 'image/webp';
  if (n.endsWith('.gif')) return 'image/gif';
  return 'image/jpeg';
}

/// Shrinks phone photos (often 4000+ px, several MB) to a size the API
/// accepts while keeping handwriting legible. Runs in a background isolate.
Future<ContentPart> preparePart(Uint8List bytes, String fileName,
    {bool cache = false}) async {
  final type = mediaTypeFor(fileName);
  if (type == 'application/pdf') return ContentPart.file(bytes, type, cache: cache);
  final resized = await compute(_resizeForApi, bytes);
  return ContentPart.file(resized ?? bytes, resized != null ? 'image/jpeg' : type,
      cache: cache);
}

Uint8List? _resizeForApi(Uint8List bytes) {
  const maxEdge = 2000;
  try {
    var image = img.decodeImage(bytes);
    if (image == null) return null;
    image = img.bakeOrientation(image); // respect EXIF rotation from phones
    final longest = max(image.width, image.height);
    if (longest > maxEdge) {
      image = image.width >= image.height
          ? img.copyResize(image, width: maxEdge)
          : img.copyResize(image, height: maxEdge);
    }
    return Uint8List.fromList(img.encodeJpg(image, quality: 85));
  } catch (_) {
    return null;
  }
}
