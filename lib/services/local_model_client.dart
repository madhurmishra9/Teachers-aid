// Local AI models: run checking and paper setting on your own computer,
// with no internet and no per-page cost.
//
// Supported servers
//  * Ollama (https://ollama.com) – native /api/chat with JSON-schema output.
//  * Any OpenAI-compatible server – LM Studio, llama.cpp server, Jan, vLLM,
//    LocalAI… via /v1/chat/completions.
//
// Reading handwriting needs a vision model, e.g. `qwen2.5vl`, `gemma3`,
// `llama3.2-vision` or `minicpm-v` in Ollama. Text-only models can still set
// question papers.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'ai_client.dart';

/// The two kinds of local server the app can talk to.
enum LocalServerKind { ollama, openai }

extension LocalServerKindX on LocalServerKind {
  String get label => switch (this) {
        LocalServerKind.ollama => 'Ollama',
        LocalServerKind.openai => 'OpenAI-compatible (LM Studio, llama.cpp, Jan…)',
      };
  String get defaultUrl => switch (this) {
        LocalServerKind.ollama => 'http://localhost:11434',
        LocalServerKind.openai => 'http://localhost:1234',
      };
}

/// Offline engine: a model served by this computer or another PC nearby.
class LocalModelClient implements AiClient {
  final LocalServerKind kind;
  final String baseUrl;
  final String model;
  final String apiKey;
  final http.Client _http;

  LocalModelClient({
    required this.kind,
    required String baseUrl,
    required this.model,
    this.apiKey = '',
    http.Client? httpClient,
  })  : baseUrl = normalizeUrl(baseUrl.isEmpty ? kind.defaultUrl : baseUrl),
        _http = httpClient ?? http.Client();

  /// Accepts addresses typed without "http://" or with a trailing slash.
  static String normalizeUrl(String url) {
    var u = url.trim();
    if (!u.startsWith('http://') && !u.startsWith('https://')) u = 'http://$u';
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }

  /// OpenAI-style servers are usually addressed as ".../v1"; accept both.
  String get _openAiBase => baseUrl.endsWith('/v1') ? baseUrl : '$baseUrl/v1';

  Map<String, String> get _headers => {
        'content-type': 'application/json',
        if (apiKey.trim().isNotEmpty) 'authorization': 'Bearer ${apiKey.trim()}',
      };

  @override
  String get label => '${kind == LocalServerKind.ollama ? 'Ollama' : 'Local server'} · $model';

  @override
  bool get supportsPdf => false;

  @override
  void close() => _http.close();

  AiException _unreachable() => AiException(
      'Cannot reach the local AI server at $baseUrl. Start '
      '${kind == LocalServerKind.ollama ? 'Ollama' : 'your model server (e.g. LM Studio → Developer → Start server)'} '
      'and check the address in Settings → AI engine.');

  /// Names of the models installed on the server (for the Settings picker).
  Future<List<String>> listModels() async {
    // Both servers return {"<list>": [{"<name>": "model-name", …}, …]}.
    final (url, listField, nameField) = kind == LocalServerKind.ollama
        ? ('$baseUrl/api/tags', 'models', 'name')
        : ('$_openAiBase/models', 'data', 'id');
    try {
      final r = await _http
          .get(Uri.parse(url), headers: _headers)
          .timeout(const Duration(seconds: 10));
      if (r.statusCode != 200) throw AiException('Server replied ${r.statusCode}: ${r.body}');
      final models = jsonDecode(r.body)[listField] as List? ?? [];
      return [for (final m in models) '${m[nameField]}']..sort();
    } on SocketException {
      throw _unreachable();
    } on http.ClientException {
      throw _unreachable();
    } on TimeoutException {
      throw _unreachable();
    }
  }

  @override
  Future<Map<String, dynamic>> structured({
    required List<ContentPart> system,
    required List<ContentPart> user,
    required Map<String, dynamic> schema,
    int maxTokens = 16000,
    int maxAttempts = 6,
  }) async {
    _checkSupported([...system, ...user]);
    // Smaller local models follow the format far better when the schema is
    // also spelled out in the prompt.
    final systemText = '${system.map((p) => p.text ?? '').join('\n\n')}\n\n'
        'Reply with ONLY one JSON object (no markdown, no explanations) that '
        'matches this JSON schema exactly:\n${jsonEncode(schema)}';

    // Each attempt can take minutes on a slow PC, so give up after three.
    final attempts = maxAttempts.clamp(1, 3);
    for (var attempt = 1;; attempt++) {
      try {
        return parseJsonObject(await _ask(systemText, user, schema, maxTokens));
      } on AiException catch (e) {
        if (!e.retryable || attempt >= attempts) rethrow;
      }
    }
  }

  /// Fails early, with a hint, when the request cannot work.
  void _checkSupported(List<ContentPart> parts) {
    if (model.trim().isEmpty) {
      throw AiException('Choose a local model in Settings → AI engine.');
    }
    if (parts.any((p) => p.mediaType == 'application/pdf')) {
      throw AiException('Local models cannot read PDF files. Add photos or images of the '
          'pages instead, or switch to the online model in Settings.');
    }
  }

  /// Sends the request once and returns the model's raw reply.
  Future<String> _ask(String systemText, List<ContentPart> user,
      Map<String, dynamic> schema, int maxTokens) async {
    final send = kind == LocalServerKind.ollama ? _ollama : _openAi;
    try {
      return await send(systemText, user, schema, maxTokens);
    } on SocketException {
      throw _unreachable();
    } on http.ClientException {
      throw _unreachable();
    } on TimeoutException {
      throw AiException(
          'The local model took too long. Try a smaller model, fewer '
          'pages per sheet, or a computer with a GPU.',
          retryable: true);
    }
  }

  Future<String> _ollama(String systemText, List<ContentPart> user,
      Map<String, dynamic> schema, int maxTokens) async {
    // Ollama attaches images to a message, so each text part starts a new user
    // message and the images that follow it belong to that message.
    final messages = <Map<String, dynamic>>[
      {'role': 'system', 'content': systemText},
    ];
    for (final p in user) {
      if (p.text != null || messages.last['role'] != 'user') {
        messages.add({'role': 'user', 'content': p.text ?? '', 'images': <String>[]});
      }
      if (p.bytes != null) (messages.last['images'] as List).add(base64Encode(p.bytes!));
    }
    final r = await _http
        .post(Uri.parse('$baseUrl/api/chat'),
            headers: _headers,
            body: jsonEncode({
              'model': model,
              'stream': false,
              'format': schema,
              'keep_alive': '30m',
              'options': {'temperature': 0, 'num_ctx': 32768, 'num_predict': maxTokens},
              'messages': messages,
            }))
        .timeout(const Duration(minutes: 30));
    final body = utf8.decode(r.bodyBytes);
    if (r.statusCode == 404 && body.contains('not found')) {
      throw AiException('Model "$model" is not installed in Ollama. Open a terminal and run:  '
          'ollama pull $model');
    }
    if (r.statusCode != 200) {
      throw AiException('Ollama error ${r.statusCode}: $body', retryable: r.statusCode >= 500);
    }
    return (jsonDecode(body)['message']?['content'] ?? '') as String;
  }

  Future<String> _openAi(String systemText, List<ContentPart> user,
      Map<String, dynamic> schema, int maxTokens) async {
    Future<http.Response> send({required bool withSchema}) => _http
        .post(Uri.parse('$_openAiBase/chat/completions'),
            headers: _headers,
            body: jsonEncode({
              'model': model,
              'temperature': 0,
              'max_tokens': maxTokens,
              'messages': [
                {'role': 'system', 'content': systemText},
                {'role': 'user', 'content': user.map(_openAiPart).toList()},
              ],
              if (withSchema)
                'response_format': {
                  'type': 'json_schema',
                  'json_schema': {'name': 'result', 'strict': true, 'schema': schema},
                },
            }))
        .timeout(const Duration(minutes: 30));

    var r = await send(withSchema: true);
    // Some servers don't support schema-constrained output; the prompt still
    // describes the format, so retry without it.
    if (r.statusCode == 400 || r.statusCode == 422) r = await send(withSchema: false);
    return _openAiAnswer(r.statusCode, utf8.decode(r.bodyBytes));
  }

  /// One text or image in the chat-completions format.
  static Map<String, dynamic> _openAiPart(ContentPart p) => p.text != null
      ? {'type': 'text', 'text': p.text}
      : {
          'type': 'image_url',
          'image_url': {'url': 'data:${p.mediaType};base64,${base64Encode(p.bytes!)}'},
        };

  /// Checks a chat-completions reply and returns the model's text.
  static String _openAiAnswer(int status, String body) {
    if (status == 401 || status == 403) {
      throw AiException('The local server rejected the API key ($status).');
    }
    if (status != 200) {
      throw AiException('Local server error $status: $body', retryable: status >= 500);
    }
    final choices = jsonDecode(body)['choices'] as List? ?? [];
    if (choices.isEmpty) throw AiException('The local server returned no answer.', retryable: true);
    return (choices.first['message']?['content'] ?? '') as String;
  }
}

/// Extracts the JSON object from a model reply that may contain reasoning
/// (`<think>…</think>`) or markdown fences around it.
Map<String, dynamic> parseJsonObject(String raw) {
  var s = raw.replaceAll(RegExp(r'<think>[\s\S]*?</think>'), '').trim();
  final start = s.indexOf('{');
  final end = s.lastIndexOf('}');
  if (start < 0 || end <= start) {
    throw AiException('The model did not return JSON.', retryable: true);
  }
  s = s.substring(start, end + 1);
  try {
    return Map<String, dynamic>.from(jsonDecode(s));
  } catch (_) {
    throw AiException('The model returned malformed JSON.', retryable: true);
  }
}
