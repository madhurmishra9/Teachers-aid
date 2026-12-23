// Common interface for the AI engines the app can use:
//  * ClaudeClient      – Anthropic's Claude API (online)
//  * OpenAiClient      – OpenAI's API, the models behind ChatGPT (online)
//  * LocalModelClient  – a model running on this PC or the local network
//                        (Ollama, LM Studio, llama.cpp server, vLLM, Jan…)

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;

/// A problem with an AI request, worded so it can be shown to the teacher.
class AiException implements Exception {
  final String message;

  /// HTTP status code, when the server answered.
  final int? status;

  /// Whether the same request may succeed if it is sent again.
  final bool retryable;
  AiException(this.message, {this.status, this.retryable = false});
  @override
  String toString() => message;
}

/// Reads a number that a model may have returned as a number or a string.
double asDouble(dynamic v, [double fallback = 0]) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v.trim().split(RegExp(r'[ /]')).first) ?? fallback;
  return fallback;
}

/// Runs [request] and repeats it after temporary problems (rate limits,
/// overloaded servers, network drops), up to [maxAttempts] times in total.
/// Permanent problems, such as a wrong API key, are thrown straight away.
Future<T> retryRequest<T>(Future<T> Function() request, {required int maxAttempts}) async {
  for (var attempt = 1;; attempt++) {
    try {
      return await request();
    } on Exception catch (error) {
      final problem = _describeFailure(error);
      if (problem == null) rethrow;
      if (!problem.retryable || attempt >= maxAttempts) throw problem;
      await Future.delayed(_waitBeforeRetry(error, attempt));
    }
  }
}

/// Turns network errors into messages for the teacher. Returns null for
/// anything that is not a request problem (i.e. a bug that must surface).
AiException? _describeFailure(Exception error) => switch (error) {
      AiException() => error,
      SocketException(:final message) => AiException('Network error: $message', retryable: true),
      http.ClientException(:final message) => AiException('Network error: $message', retryable: true),
      TimeoutException() => AiException('The request timed out.', retryable: true),
      _ => null,
    };

/// How long to wait before attempt number [attempt] + 1.
Duration _waitBeforeRetry(Exception error, int attempt) => switch (error) {
      // The request already waited for minutes, so try again immediately.
      TimeoutException() => Duration.zero,
      // Busy server: wait 1 s, 2 s, 4 s… plus a random part, so that parallel
      // requests don't all come back at the same moment.
      AiException() => Duration(milliseconds: 1000 * (1 << (attempt - 1)) + Random().nextInt(750)),
      // Network drop: wait 2 s, 4 s, 6 s…
      _ => Duration(seconds: 2 * attempt),
    };

/// An AI engine that answers with JSON matching a schema.
abstract class AiClient {
  /// Human-readable engine name, e.g. "Claude Opus 5.5" or "Ollama · qwen2.5vl".
  String get label;

  /// Whether PDF pages can be sent directly (local models need images).
  bool get supportsPdf;

  /// Sends the instructions ([system]) and the pages / question ([user]) and
  /// returns the model's answer as a JSON object that follows [schema].
  Future<Map<String, dynamic>> structured({
    required List<ContentPart> system,
    required List<ContentPart> user,
    required Map<String, dynamic> schema,
    int maxTokens = 16000,
    int maxAttempts = 6,
  });

  /// Releases the network connection.
  void close();
}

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

  /// This part as a Claude Messages API content block.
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

/// Returns an upright JPEG of at most 2000 px, or null if the bytes are not a
/// readable image (the original is then sent unchanged).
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
