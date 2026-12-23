// OpenAI (ChatGPT) API client over raw HTTPS, using the Responses API with
// Structured Outputs. Used as an alternative online engine to Claude for
// reading question papers, checking answer sheets and setting papers.
//
// Note: a ChatGPT Plus / Pro subscription does not include API access. The
// teacher needs an API key from platform.openai.com (billed per use).

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;

import 'ai_client.dart';

export 'ai_client.dart';

/// Models suggested in Settings. "Test key & list models" adds every other
/// model the account can use.
const openaiModels = <String, String>{
  'gpt-6.3-astra': 'GPT-6.3 Astra (most capable)',
  'gpt-6.2-sol': 'GPT-6.2 Sol (recommended)',
  'gpt-6.1-terra': 'GPT-6.1 Terra (faster)',
  'gpt-6-luna': 'GPT-6 Luna (cheapest)',
};

const defaultOpenAiModel = 'gpt-6.2-sol';

/// Online engine: OpenAI's GPT models, the ones behind ChatGPT.
class OpenAiClient implements AiClient {
  static const defaultBaseUrl = 'https://api.openai.com/v1';

  final String apiKey;
  final String model;
  final String effort; // low | medium | high | xhigh | max
  final String baseUrl;
  final http.Client _http;

  OpenAiClient({
    required this.apiKey,
    required this.model,
    this.effort = 'high',
    String baseUrl = defaultBaseUrl,
    http.Client? httpClient,
  }) : baseUrl = baseUrl.endsWith('/') ? baseUrl.substring(0, baseUrl.length - 1) : baseUrl,
       _http = httpClient ?? http.Client();

  @override
  String get label => openaiModels[model]?.split(' (').first ?? model;

  @override
  bool get supportsPdf => true;

  @override
  void close() => _http.close();

  Map<String, String> get _headers => {'content-type': 'application/json', 'authorization': 'Bearer ${apiKey.trim()}'};

  /// Chat / vision models available to this API key (for the Settings picker).
  Future<List<String>> listModels() async {
    if (apiKey.trim().isEmpty) throw AiException('Enter your OpenAI API key first.');
    final http.Response r;
    try {
      r = await _http.get(Uri.parse('$baseUrl/models'), headers: _headers).timeout(const Duration(seconds: 20));
    } on SocketException catch (e) {
      throw AiException('Network error: ${e.message}');
    } on http.ClientException catch (e) {
      throw AiException('Network error: ${e.message}');
    } on TimeoutException {
      throw AiException('OpenAI did not answer. Check the internet connection.');
    }
    if (r.statusCode != 200) throw _error(r.statusCode, utf8.decode(r.bodyBytes));
    final data = (jsonDecode(utf8.decode(r.bodyBytes))['data'] as List? ?? []);
    final ids = [for (final m in data) '${m['id']}'].where(isChatModel).toList()..sort();
    return ids;
  }

  /// Filters out embedding, audio, image-generation and moderation models.
  static bool isChatModel(String id) {
    final i = id.toLowerCase();
    if (!(i.startsWith('gpt-') || i.startsWith('chatgpt-') || RegExp(r'^o\d').hasMatch(i))) {
      return false;
    }
    const excluded = [
      'audio',
      'realtime',
      'tts',
      'transcribe',
      'image',
      'embedding',
      'moderation',
      'search',
      'instruct',
      'codex',
      'speech',
      'dall-e',
      'whisper',
    ];
    return !excluded.any(i.contains);
  }

  @override
  Future<Map<String, dynamic>> structured({
    required List<ContentPart> system,
    required List<ContentPart> user,
    required Map<String, dynamic> schema,
    int maxTokens = 16000,
    int maxAttempts = 6,
  }) async {
    if (apiKey.trim().isEmpty) {
      throw AiException('No OpenAI API key set. Add one in Settings → AI engine.');
    }
    if (model.trim().isEmpty) {
      throw AiException('Choose an OpenAI model in Settings → AI engine.');
    }

    Future<Map<String, dynamic>> ask({required bool withReasoning}) {
      final body = jsonEncode(requestBody(
        system: system,
        user: user,
        schema: schema,
        maxTokens: maxTokens,
        withReasoning: withReasoning,
      ));
      return retryRequest(() => _send(body), maxAttempts: maxAttempts);
    }

    try {
      return await ask(withReasoning: true);
    } on AiException catch (e) {
      // Older or non-reasoning models reject the reasoning settings (or the
      // chosen effort level); ask again without them.
      if (!_isReasoningRejected(e)) rethrow;
      return ask(withReasoning: false);
    }
  }

  static bool _isReasoningRejected(AiException e) =>
      e.status == 400 && e.message.toLowerCase().contains('reasoning');

  /// The Responses API request (public for tests).
  Map<String, dynamic> requestBody({
    required List<ContentPart> system,
    required List<ContentPart> user,
    required Map<String, dynamic> schema,
    int maxTokens = 16000,
    bool withReasoning = true,
  }) => {
    'model': model,
    'instructions': system.map((p) => p.text ?? '').where((t) => t.isNotEmpty).join('\n\n'),
    'input': [
      {
        'role': 'user',
        'content': [for (final p in user) _part(p)],
      },
    ],
    'text': {
      'format': {'type': 'json_schema', 'name': 'result', 'schema': schema, 'strict': true},
    },
    if (withReasoning) 'reasoning': {'effort': effort},
    // Reasoning tokens count towards this limit, so leave room for them.
    'max_output_tokens': max(maxTokens * 2, 32000),
    // Answer sheets are student data: don't keep them on OpenAI's side.
    'store': false,
  };

  /// One text, photo or PDF in the Responses API format.
  static Map<String, dynamic> _part(ContentPart p) {
    if (p.text != null) return {'type': 'input_text', 'text': p.text};
    final data = 'data:${p.mediaType};base64,${base64Encode(p.bytes!)}';
    if (p.mediaType == 'application/pdf') {
      return {'type': 'input_file', 'filename': 'document.pdf', 'file_data': data};
    }
    // High detail keeps handwriting legible.
    return {'type': 'input_image', 'image_url': data, 'detail': 'high'};
  }

  /// Turns an error reply into a message for the teacher.
  AiException _error(int status, String text) {
    String msg = text;
    String code = '';
    try {
      final err = jsonDecode(text)['error'];
      msg = err['message'] ?? text;
      code = '${err['code'] ?? err['type'] ?? ''}';
    } catch (_) {
      // Not JSON (e.g. a proxy error page): show the reply as it is.
    }
    if (status == 401) {
      return AiException('The OpenAI API key was rejected. Check it in Settings.', status: status);
    }
    if (code == 'insufficient_quota') {
      return AiException(
        'Your OpenAI account has no credit left. Add credit at platform.openai.com → Billing '
        '(a ChatGPT subscription does not include API use).',
        status: status,
      );
    }
    if (status == 404 || code == 'model_not_found') {
      return AiException(
        'OpenAI model "$model" is not available to this API key. Choose another model in Settings.',
        status: status,
      );
    }
    final retryable = status == 429 || status >= 500;
    return AiException('OpenAI API error $status: $msg', status: status, retryable: retryable);
  }

  Future<Map<String, dynamic>> _send(String body) async {
    final res = await _http
        .post(Uri.parse('$baseUrl/responses'), headers: _headers, body: body)
        .timeout(const Duration(minutes: 10));
    final text = utf8.decode(res.bodyBytes);
    if (res.statusCode != 200) throw _error(res.statusCode, text);
    return parseResponse(jsonDecode(text) as Map<String, dynamic>);
  }

  /// Extracts the structured JSON from a Responses API reply.
  static Map<String, dynamic> parseResponse(Map<String, dynamic> json) {
    _throwIfUnfinished(json);
    final answer = StringBuffer();
    for (final part in _messageParts(json)) {
      if (part['type'] == 'refusal') {
        throw AiException('The model declined to process this page: ${part['refusal'] ?? ''}'.trim());
      }
      if (part['type'] == 'output_text') answer.write(part['text'] ?? '');
    }
    // Some gateways only fill in the top-level shortcut field.
    if (answer.isEmpty && json['output_text'] is String) answer.write(json['output_text']);
    try {
      return Map<String, dynamic>.from(jsonDecode('$answer'));
    } catch (_) {
      throw AiException('Could not read the model response as JSON.', retryable: true);
    }
  }

  /// Reports replies that were blocked, cut off or failed on OpenAI's side.
  static void _throwIfUnfinished(Map<String, dynamic> json) {
    final reason = (json['incomplete_details'] as Map?)?['reason'];
    switch (json['status']) {
      case 'incomplete' when reason == 'content_filter':
        throw AiException('The model declined to process this page.');
      case 'incomplete':
        throw AiException('The answer was cut off (too long). Try fewer pages per request.');
      case 'failed':
        throw AiException(
            'OpenAI could not complete the request: '
            '${json['error']?['message'] ?? 'unknown error'}',
            retryable: true);
    }
  }

  /// Content parts of the answer. The reply also holds other items, such as
  /// the model's reasoning, which are skipped.
  static Iterable<Map> _messageParts(Map<String, dynamic> json) => (json['output'] as List? ?? [])
      .whereType<Map>()
      .where((item) => item['type'] == 'message')
      .expand((item) => item['content'] as List? ?? [])
      .whereType<Map>();
}
