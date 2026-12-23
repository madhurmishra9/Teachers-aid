// Picks the AI engine chosen in Settings: online Claude, online OpenAI
// (ChatGPT models) or a local model.

import 'claude_client.dart';
import 'local_model_client.dart';
import 'openai_client.dart';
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
  if (s.useOpenAi) {
    return OpenAiClient(apiKey: s.openaiApiKey, model: s.openaiModel, effort: s.effort);
  }
  return ClaudeClient(apiKey: s.apiKey, model: s.model, effort: s.effort);
}

/// Short description of the active engine for the UI.
String aiEngineLabel(AppSettings s) {
  if (s.useLocalAi) return 'Local · ${s.localModel.isEmpty ? 'no model chosen' : s.localModel}';
  if (s.useOpenAi) {
    return 'ChatGPT · ${openaiModels[s.openaiModel]?.split(' (').first ?? s.openaiModel}';
  }
  return 'Claude · ${claudeModels[s.model]?.split(' (').first.replaceFirst('Claude ', '') ?? s.model}';
}

/// Whether the active engine is set up enough to try a request.
bool aiEngineReady(AppSettings s) {
  if (s.useLocalAi) return s.localModel.trim().isNotEmpty;
  if (s.useOpenAi) return s.openaiApiKey.trim().isNotEmpty && s.openaiModel.trim().isNotEmpty;
  return s.apiKey.trim().isNotEmpty;
}

/// What to tell the teacher when the active engine is not set up yet.
String aiEngineSetupHint(AppSettings s) {
  if (s.useLocalAi) return 'Choose a local model in AI engine settings first.';
  if (s.useOpenAi) return 'Add your OpenAI API key in AI engine settings first.';
  return 'Add your Claude API key in AI engine settings first.';
}

/// Parallel requests: local models usually serve one request at a time.
int aiConcurrency(AppSettings s) => (s.useLocalAi ? s.localConcurrency : s.concurrency).clamp(1, 16);
