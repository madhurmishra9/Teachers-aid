// Picks the AI engine chosen in Settings (online Claude or a local model).

import 'claude_client.dart';
import 'local_model_client.dart';
import 'store.dart';

export 'ai_client.dart';

AiClient createAiClient(AppSettings s) {
  if (s.useLocalAi) {
    return LocalModelClient(
      kind: s.localKind == 'openai' ? LocalServerKind.openai : LocalServerKind.ollama,
      baseUrl: s.localUrl,
      model: s.localModel,
      apiKey: s.localApiKey,
    );
  }
  return ClaudeClient(apiKey: s.apiKey, model: s.model, effort: s.effort);
}

/// Short description of the active engine for the UI.
String aiEngineLabel(AppSettings s) => s.useLocalAi
    ? 'Local · ${s.localModel.isEmpty ? 'no model chosen' : s.localModel}'
    : 'Online · ${claudeModels[s.model]?.split(' (').first ?? s.model}';

/// Whether the active engine is set up enough to try a request.
bool aiEngineReady(AppSettings s) =>
    s.useLocalAi ? s.localModel.trim().isNotEmpty : s.apiKey.trim().isNotEmpty;

/// Parallel requests: local models usually serve one request at a time.
int aiConcurrency(AppSettings s) =>
    (s.useLocalAi ? s.localConcurrency : s.concurrency).clamp(1, 16);
