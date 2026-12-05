// Common interface for the AI engines the app can use:
//  * ClaudeClient      – Anthropic's Claude API (online)
//  * LocalModelClient  – a model running on this PC or the local network
//                        (Ollama, LM Studio, llama.cpp server, vLLM, Jan…)

import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

class AiException implements Exception {
  final String message;
  final int? status;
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

/// An AI engine that answers with JSON matching a schema.
abstract class AiClient {
  /// Human-readable engine name, e.g. "Claude Opus 5.5" or "Ollama · qwen2.5vl".
  String get label;

  /// Whether PDF pages can be sent directly (local models need images).
  bool get supportsPdf;

  Future<Map<String, dynamic>> structured({
    required List<ContentPart> system,
    required List<ContentPart> user,
    required Map<String, dynamic> schema,
    int maxTokens = 16000,
    int maxAttempts = 6,
  });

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
