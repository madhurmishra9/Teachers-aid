// UI for choosing the AI engine: online Claude, online ChatGPT (OpenAI) or a
// local model.

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/ai_engine.dart';
import '../services/claude_client.dart';
import '../services/local_model_client.dart';
import '../services/openai_client.dart';
import '../services/store.dart';
import 'common.dart';

/// Compact chip showing the active engine; tap to switch on demand.
class AiEngineChip extends StatelessWidget {
  const AiEngineChip({super.key});

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final s = store.settings;
    return PopupMenuButton<String>(
      tooltip: 'Choose AI engine',
      onSelected: (v) async {
        if (v == 'settings') {
          await Navigator.push(context, MaterialPageRoute(builder: (_) => const AiEngineSettingsPage()));
          return;
        }
        s.aiProvider = v;
        await store.saveSettings();
        if (context.mounted && !aiEngineReady(s)) showSnack(context, aiEngineSetupHint(s));
      },
      itemBuilder: (_) => [
        CheckedPopupMenuItem(value: 'claude', checked: s.aiProvider == 'claude', child: const Text('Claude (online)')),
        CheckedPopupMenuItem(
            value: 'openai', checked: s.useOpenAi, child: const Text('ChatGPT / OpenAI (online)')),
        CheckedPopupMenuItem(
            value: 'local',
            checked: s.useLocalAi,
            child: Text('Local model${s.localModel.isEmpty ? '' : ' (${s.localModel})'}')),
        const PopupMenuDivider(),
        const PopupMenuItem(value: 'settings', child: Text('AI engine settings…')),
      ],
      child: Chip(
        avatar: Icon(s.useLocalAi ? Icons.computer : Icons.cloud_outlined, size: 18),
        label: Text(aiEngineLabel(s)),
        deleteIcon: const Icon(Icons.arrow_drop_down),
        onDeleted: null,
      ),
    );
  }
}

class AiEngineSettingsPage extends StatelessWidget {
  const AiEngineSettingsPage({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('AI engine')),
        body: ListView(padding: const EdgeInsets.all(16), children: const [AiEngineSettings()]),
      );
}

/// Settings section: Claude, ChatGPT (OpenAI) or local, and each engine's
/// key / server / model.
class AiEngineSettings extends StatefulWidget {
  const AiEngineSettings({super.key});
  @override
  State<AiEngineSettings> createState() => _AiEngineSettingsState();
}

class _AiEngineSettingsState extends State<AiEngineSettings> {
  late final AppStore store = context.read<AppStore>();
  late final keyCtrl = TextEditingController(text: store.settings.apiKey);
  late final urlCtrl = TextEditingController(
      text: store.settings.localUrl.isEmpty ? kind.defaultUrl : store.settings.localUrl);
  late final modelCtrl = TextEditingController(text: store.settings.localModel);
  late final localKeyCtrl = TextEditingController(text: store.settings.localApiKey);
  late final openaiKeyCtrl = TextEditingController(text: store.settings.openaiApiKey);
  bool showKey = false;
  bool showOpenAiKey = false;
  bool checkingOpenAi = false;
  String? openAiStatus;
  bool openAiStatusOk = false;
  List<String> openAiAvailable = [];
  bool checking = false;
  String? status;
  bool statusOk = false;
  List<String> models = [];

  LocalServerKind get kind =>
      store.settings.localKind == 'openai' ? LocalServerKind.openai : LocalServerKind.ollama;

  Future<void> _check() async {
    setState(() {
      checking = true;
      status = null;
    });
    final c = LocalModelClient(
        kind: kind, baseUrl: store.settings.localUrl, model: '', apiKey: store.settings.localApiKey);
    try {
      final m = await c.listModels();
      setState(() {
        models = m;
        statusOk = true;
        status = m.isEmpty
            ? 'Connected, but no models are installed yet.'
            : 'Connected · ${m.length} model(s) available.';
      });
    } catch (e) {
      setState(() {
        statusOk = false;
        status = '$e';
      });
    } finally {
      c.close();
      if (mounted) setState(() => checking = false);
    }
  }

  Future<void> _checkOpenAi() async {
    setState(() {
      checkingOpenAi = true;
      openAiStatus = null;
    });
    final c = OpenAiClient(apiKey: store.settings.openaiApiKey, model: '');
    try {
      final m = await c.listModels();
      setState(() {
        openAiAvailable = m;
        openAiStatusOk = true;
        openAiStatus = 'Key works · ${m.length} model(s) available to this account.';
      });
    } catch (e) {
      setState(() {
        openAiStatusOk = false;
        openAiStatus = '$e';
      });
    } finally {
      c.close();
      if (mounted) setState(() => checkingOpenAi = false);
    }
  }

  @override
  void dispose() {
    for (final c in [keyCtrl, urlCtrl, modelCtrl, localKeyCtrl, openaiKeyCtrl]) {
      c.dispose();
    }
    super.dispose();
  }

  void _save() => store.saveSettings();

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppStore>().settings;
    final t = Theme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('AI engine', style: t.textTheme.titleMedium),
      const SizedBox(height: 8),
      SegmentedButton<String>(
        segments: const [
          ButtonSegment(value: 'claude', icon: Icon(Icons.cloud_outlined), label: Text('Claude')),
          ButtonSegment(value: 'openai', icon: Icon(Icons.cloud_outlined), label: Text('ChatGPT')),
          ButtonSegment(value: 'local', icon: Icon(Icons.computer), label: Text('Local')),
        ],
        selected: {s.aiProvider},
        onSelectionChanged: (v) {
          s.aiProvider = v.first;
          _save();
          if (s.useLocalAi && models.isEmpty) _check();
        },
      ),
      const SizedBox(height: 6),
      Text(
        switch (s.aiProvider) {
          'local' => 'Papers are checked by a model running on this computer (or another PC on your network). '
              'Works offline and costs nothing per page, but is slower and usually less accurate on '
              'handwriting than the online models. Review marks carefully.',
          'openai' => 'Papers are checked by OpenAI\'s GPT models (the models behind ChatGPT) over the '
              'internet. Needs an OpenAI API key and internet, and each page costs a little.',
          _ => 'Papers are checked by Claude over the internet. Needs a Claude API key and internet, '
              'and each page costs a little.',
        },
        style: t.textTheme.bodySmall,
      ),
      const SizedBox(height: 16),
      if (s.aiProvider == 'claude') ...[
        TextField(
          controller: keyCtrl,
          obscureText: !showKey,
          decoration: InputDecoration(
            labelText: 'Claude API key',
            helperText: 'Create one at console.anthropic.com → API keys. It is stored only on this device '
                'and is never shared with your other devices.',
            helperMaxLines: 3,
            suffixIcon: IconButton(
              icon: Icon(showKey ? Icons.visibility_off : Icons.visibility),
              onPressed: () => setState(() => showKey = !showKey),
            ),
          ),
          onChanged: (v) {
            s.apiKey = v.trim();
            _save();
          },
        ),
        const SizedBox(height: 16),
        DropdownButtonFormField<String>(
          initialValue: claudeModels.containsKey(s.model) ? s.model : claudeModels.keys.first,
          decoration: const InputDecoration(labelText: 'Model'),
          items: [
            for (final e in claudeModels.entries) DropdownMenuItem(value: e.key, child: Text(e.value)),
          ],
          onChanged: (v) {
            s.model = v!;
            _save();
          },
        ),
      ],
      if (s.useOpenAi) ...[
        TextField(
          controller: openaiKeyCtrl,
          obscureText: !showOpenAiKey,
          decoration: InputDecoration(
            labelText: 'OpenAI API key',
            helperText: 'Create one at platform.openai.com → API keys and add credit under Billing. '
                'A ChatGPT Plus/Pro subscription does not include API use. The key is stored only on '
                'this device and is never shared with your other devices.',
            helperMaxLines: 4,
            suffixIcon: IconButton(
              icon: Icon(showOpenAiKey ? Icons.visibility_off : Icons.visibility),
              onPressed: () => setState(() => showOpenAiKey = !showOpenAiKey),
            ),
          ),
          onChanged: (v) {
            s.openaiApiKey = v.trim();
            _save();
          },
        ),
        const SizedBox(height: 16),
        DropdownButtonFormField<String>(
          key: ValueKey(openAiAvailable.length),
          initialValue: s.openaiModel,
          isExpanded: true,
          decoration: const InputDecoration(
            labelText: 'Model',
            helperText: 'Press "Test key & list models" to see every model your account can use.',
          ),
          items: [
            for (final id in {...openaiModels.keys, ...openAiAvailable, s.openaiModel})
              DropdownMenuItem(value: id, child: Text(openaiModels[id] ?? id, overflow: TextOverflow.ellipsis)),
          ],
          onChanged: (v) {
            s.openaiModel = v!;
            _save();
          },
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: checkingOpenAi ? null : _checkOpenAi,
            icon: checkingOpenAi
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.key),
            label: const Text('Test key & list models'),
          ),
        ),
        if (openAiStatus != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(openAiStatus!,
                style: t.textTheme.bodySmall
                    ?.copyWith(color: openAiStatusOk ? Colors.green.shade700 : t.colorScheme.error)),
          ),
      ],
      if (!s.useLocalAi) ...[
        const SizedBox(height: 16),
        DropdownButtonFormField<String>(
          initialValue: s.effort,
          decoration: const InputDecoration(
            labelText: 'Checking thoroughness',
            helperText: 'Higher is more careful with long or tricky answers but slower and costs more.',
          ),
          items: const [
            DropdownMenuItem(value: 'low', child: Text('Low – objective / MCQ papers')),
            DropdownMenuItem(value: 'medium', child: Text('Medium')),
            DropdownMenuItem(value: 'high', child: Text('High (recommended)')),
            DropdownMenuItem(value: 'xhigh', child: Text('Very high')),
            DropdownMenuItem(value: 'max', child: Text('Maximum')),
          ],
          onChanged: (v) {
            s.effort = v!;
            _save();
          },
        ),
        const SizedBox(height: 16),
        Text('Sheets checked at the same time: ${s.concurrency}'),
        Slider(
          value: s.concurrency.toDouble(),
          min: 1,
          max: 16,
          divisions: 15,
          label: '${s.concurrency}',
          onChanged: (v) {
            s.concurrency = v.round();
            _save();
          },
        ),
        Text(
          'More parallel checks finish a stack of 100+ sheets faster. Lower it if you see '
          '"rate limit" errors; failed sheets are retried automatically.',
          style: t.textTheme.bodySmall,
        ),
      ] else ...[
        DropdownButtonFormField<String>(
          initialValue: s.localKind,
          decoration: const InputDecoration(labelText: 'Local AI server'),
          items: [
            for (final k in LocalServerKind.values)
              DropdownMenuItem(value: k == LocalServerKind.ollama ? 'ollama' : 'openai', child: Text(k.label)),
          ],
          onChanged: (v) {
            s.localKind = v!;
            if (urlCtrl.text.trim().isEmpty ||
                LocalServerKind.values.any((k) => LocalModelClient.normalizeUrl(urlCtrl.text) == k.defaultUrl)) {
              urlCtrl.text = kind.defaultUrl;
              s.localUrl = kind.defaultUrl;
            }
            models = [];
            _save();
            _check();
          },
        ),
        TextField(
          controller: urlCtrl,
          decoration: InputDecoration(
            labelText: 'Server address',
            hintText: kind.defaultUrl,
            helperText: 'Use localhost for this computer, or another PC\'s address on your network '
                '(e.g. http://192.168.1.20:11434) to use its model from a phone or laptop.',
            helperMaxLines: 3,
          ),
          onChanged: (v) {
            s.localUrl = v.trim();
            _save();
          },
        ),
        if (kind == LocalServerKind.openai)
          TextField(
            controller: localKeyCtrl,
            obscureText: true,
            decoration: const InputDecoration(labelText: 'API key (only if your server needs one)'),
            onChanged: (v) {
              s.localApiKey = v.trim();
              _save();
            },
          ),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
            child: models.isEmpty
                ? TextField(
                    controller: modelCtrl,
                    decoration: const InputDecoration(
                        labelText: 'Model name', hintText: 'e.g. qwen2.5vl:7b or gemma3:12b'),
                    onChanged: (v) {
                      s.localModel = v.trim();
                      _save();
                    },
                  )
                : DropdownButtonFormField<String>(
                    initialValue: models.contains(s.localModel) ? s.localModel : null,
                    decoration: const InputDecoration(labelText: 'Model'),
                    hint: const Text('Choose a model'),
                    items: [for (final m in models) DropdownMenuItem(value: m, child: Text(m))],
                    onChanged: (v) {
                      s.localModel = v ?? '';
                      modelCtrl.text = s.localModel;
                      _save();
                    },
                  ),
          ),
          const SizedBox(width: 12),
          OutlinedButton.icon(
            onPressed: checking ? null : _check,
            icon: checking
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.wifi_tethering),
            label: const Text('Test & list models'),
          ),
        ]),
        if (status != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(status!,
                style: t.textTheme.bodySmall?.copyWith(color: statusOk ? Colors.green.shade700 : t.colorScheme.error)),
          ),
        const SizedBox(height: 16),
        Text('Sheets checked at the same time: ${s.localConcurrency}'),
        Slider(
          value: s.localConcurrency.toDouble(),
          min: 1,
          max: 4,
          divisions: 3,
          label: '${s.localConcurrency}',
          onChanged: (v) {
            s.localConcurrency = v.round();
            _save();
          },
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Setting up a local model${Platform.isWindows ? ' on Windows' : ''}',
                  style: t.textTheme.titleSmall),
              const SizedBox(height: 6),
              const Text(
                '1. Install Ollama from ollama.com (Windows, macOS or Linux).\n'
                '2. Open a terminal / PowerShell and download a vision model, e.g.\n'
                '      ollama pull qwen2.5vl:7b      (8 GB+ RAM or a GPU)\n'
                '      ollama pull gemma3:4b         (smaller computers)\n'
                '3. Press "Test & list models" above and pick the model.\n\n'
                'LM Studio also works: load a vision model, start its server '
                '(Developer → Start server) and choose "OpenAI-compatible".\n\n'
                'Local models read images, not PDF files – add photos of the pages. '
                'A computer with a graphics card (GPU) is much faster.',
              ),
            ]),
          ),
        ),
      ],
    ]);
  }
}
