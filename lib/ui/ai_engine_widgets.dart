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

/// The engine settings as a page of their own, opened from [AiEngineChip].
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

  // Result of "Test key & list models" for OpenAI.
  bool checkingOpenAi = false;
  String? openAiStatus;
  bool openAiStatusOk = false;
  List<String> openAiAvailable = [];

  // Result of "Test & list models" for the local server.
  bool checking = false;
  String? status;
  bool statusOk = false;
  List<String> models = [];

  LocalServerKind get kind =>
      store.settings.localKind == 'openai' ? LocalServerKind.openai : LocalServerKind.ollama;

  /// Asks the local server which models it has.
  Future<void> _check() async {
    setState(() {
      checking = true;
      status = null;
    });
    final c = LocalModelClient(
        kind: kind, baseUrl: store.settings.localUrl, model: '', apiKey: store.settings.localApiKey);
    try {
      final m = await c.listModels();
      if (!mounted) return;
      setState(() {
        models = m;
        statusOk = true;
        status = m.isEmpty
            ? 'Connected, but no models are installed yet.'
            : 'Connected · ${m.length} model(s) available.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        statusOk = false;
        status = '$e';
      });
    } finally {
      c.close();
      if (mounted) setState(() => checking = false);
    }
  }

  /// Checks the OpenAI key by asking which models it can use.
  Future<void> _checkOpenAi() async {
    setState(() {
      checkingOpenAi = true;
      openAiStatus = null;
    });
    final c = OpenAiClient(apiKey: store.settings.openaiApiKey, model: '');
    try {
      final m = await c.listModels();
      if (!mounted) return;
      setState(() {
        openAiAvailable = m;
        openAiStatusOk = true;
        openAiStatus = 'Key works · ${m.length} model(s) available to this account.';
      });
    } catch (e) {
      if (!mounted) return;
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

  /// Applies a change made in the form and saves it.
  void _update(VoidCallback change) {
    change();
    _save();
  }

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
          _update(() => s.aiProvider = v.first);
          if (s.useLocalAi && models.isEmpty) _check();
        },
      ),
      const SizedBox(height: 6),
      Text(_engineDescription(s), style: t.textTheme.bodySmall),
      const SizedBox(height: 16),
      ...switch (s.aiProvider) {
        'local' => _localSettings(s),
        'openai' => [..._openAiSettings(s), ..._onlineTuning(s)],
        _ => [..._claudeSettings(s), ..._onlineTuning(s)],
      },
    ]);
  }

  String _engineDescription(AppSettings s) => switch (s.aiProvider) {
        'local' => 'Papers are checked by a model running on this computer (or another PC on your network). '
            'Works offline and costs nothing per page, but is slower and usually less accurate on '
            'handwriting than the online models. Review marks carefully.',
        'openai' => 'Papers are checked by OpenAI\'s GPT models (the models behind ChatGPT) over the '
            'internet. Needs an OpenAI API key and internet, and each page costs a little.',
        _ => 'Papers are checked by Claude over the internet. Needs a Claude API key and internet, '
            'and each page costs a little.',
      };

  // ---- Claude --------------------------------------------------------------

  List<Widget> _claudeSettings(AppSettings s) => [
        _apiKeyField(
          controller: keyCtrl,
          label: 'Claude API key',
          help: 'Create one at console.anthropic.com → API keys. It is stored only on this device '
              'and is never shared with your other devices.',
          helpLines: 3,
          visible: showKey,
          onToggleVisible: () => setState(() => showKey = !showKey),
          onChanged: (v) => _update(() => s.apiKey = v),
        ),
        const SizedBox(height: 16),
        DropdownButtonFormField<String>(
          initialValue: claudeModels.containsKey(s.model) ? s.model : claudeModels.keys.first,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Model'),
          items: [
            for (final e in claudeModels.entries)
              DropdownMenuItem(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis)),
          ],
          onChanged: (v) => _update(() => s.model = v!),
        ),
      ];

  // ---- ChatGPT (OpenAI) ----------------------------------------------------

  List<Widget> _openAiSettings(AppSettings s) => [
        _apiKeyField(
          controller: openaiKeyCtrl,
          label: 'OpenAI API key',
          help: 'Create one at platform.openai.com → API keys and add credit under Billing. '
              'A ChatGPT Plus/Pro subscription does not include API use. The key is stored only on '
              'this device and is never shared with your other devices.',
          helpLines: 4,
          visible: showOpenAiKey,
          onToggleVisible: () => setState(() => showOpenAiKey = !showOpenAiKey),
          onChanged: (v) => _update(() => s.openaiApiKey = v),
        ),
        const SizedBox(height: 16),
        DropdownButtonFormField<String>(
          // Rebuild the field when the list of available models arrives.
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
          onChanged: (v) => _update(() => s.openaiModel = v!),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: _testButton('Test key & list models', Icons.key,
              busy: checkingOpenAi, onPressed: _checkOpenAi),
        ),
        if (openAiStatus != null) _statusText(openAiStatus!, ok: openAiStatusOk),
      ];

  // ---- Both online engines -------------------------------------------------

  /// Thoroughness and number of parallel checks.
  List<Widget> _onlineTuning(AppSettings s) => [
        const SizedBox(height: 16),
        DropdownButtonFormField<String>(
          initialValue: s.effort,
          isExpanded: true,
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
          onChanged: (v) => _update(() => s.effort = v!),
        ),
        const SizedBox(height: 16),
        ..._parallelSlider(s.concurrency, max: 16, onChanged: (v) => s.concurrency = v),
        Text(
          'More parallel checks finish a stack of 100+ sheets faster. Lower it if you see '
          '"rate limit" errors; failed sheets are retried automatically.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ];

  // ---- Local model ---------------------------------------------------------

  List<Widget> _localSettings(AppSettings s) => [
        DropdownButtonFormField<String>(
          initialValue: s.localKind,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Local AI server'),
          items: [
            for (final k in LocalServerKind.values)
              DropdownMenuItem(
                  value: k == LocalServerKind.ollama ? 'ollama' : 'openai',
                  child: Text(k.label, overflow: TextOverflow.ellipsis)),
          ],
          onChanged: (v) => _changeServerKind(s, v!),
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
          onChanged: (v) => _update(() => s.localUrl = v.trim()),
        ),
        if (kind == LocalServerKind.openai)
          TextField(
            controller: localKeyCtrl,
            obscureText: true,
            decoration: const InputDecoration(labelText: 'API key (only if your server needs one)'),
            onChanged: (v) => _update(() => s.localApiKey = v.trim()),
          ),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: _localModelField(s)),
          const SizedBox(width: 12),
          _testButton('Test & list models', Icons.wifi_tethering, busy: checking, onPressed: _check),
        ]),
        if (status != null) _statusText(status!, ok: statusOk),
        const SizedBox(height: 16),
        ..._parallelSlider(s.localConcurrency, max: 4, onChanged: (v) => s.localConcurrency = v),
        _localHelpCard(),
      ];

  /// Switches between Ollama and OpenAI-style servers. The address follows,
  /// unless the teacher entered their own.
  void _changeServerKind(AppSettings s, String newKind) {
    s.localKind = newKind;
    final current = urlCtrl.text.trim();
    final isDefault = LocalServerKind.values.any((k) => LocalModelClient.normalizeUrl(current) == k.defaultUrl);
    if (current.isEmpty || isDefault) {
      urlCtrl.text = kind.defaultUrl;
      s.localUrl = kind.defaultUrl;
    }
    models = [];
    _save();
    _check();
  }

  /// Free text until the server has told us which models it has.
  Widget _localModelField(AppSettings s) {
    if (models.isEmpty) {
      return TextField(
        controller: modelCtrl,
        decoration:
            const InputDecoration(labelText: 'Model name', hintText: 'e.g. qwen2.5vl:7b or gemma3:12b'),
        onChanged: (v) => _update(() => s.localModel = v.trim()),
      );
    }
    return DropdownButtonFormField<String>(
      initialValue: models.contains(s.localModel) ? s.localModel : null,
      isExpanded: true,
      decoration: const InputDecoration(labelText: 'Model'),
      hint: const Text('Choose a model'),
      items: [
        for (final m in models)
          DropdownMenuItem(value: m, child: Text(m, overflow: TextOverflow.ellipsis)),
      ],
      onChanged: (v) => _update(() {
        s.localModel = v ?? '';
        modelCtrl.text = s.localModel;
      }),
    );
  }

  Widget _localHelpCard() {
    final t = Theme.of(context);
    return Card(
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
    );
  }

  // ---- Shared building blocks ----------------------------------------------

  /// Password-style field with an eye button to show the key.
  Widget _apiKeyField({
    required TextEditingController controller,
    required String label,
    required String help,
    required int helpLines,
    required bool visible,
    required VoidCallback onToggleVisible,
    required ValueChanged<String> onChanged,
  }) =>
      TextField(
        controller: controller,
        obscureText: !visible,
        decoration: InputDecoration(
          labelText: label,
          helperText: help,
          helperMaxLines: helpLines,
          suffixIcon: IconButton(
            icon: Icon(visible ? Icons.visibility_off : Icons.visibility),
            onPressed: onToggleVisible,
          ),
        ),
        // Pasted keys often come with a stray space or line break.
        onChanged: (v) => onChanged(v.trim()),
      );

  Widget _testButton(String label, IconData icon, {required bool busy, required VoidCallback onPressed}) =>
      OutlinedButton.icon(
        onPressed: busy ? null : onPressed,
        icon: busy ? buttonSpinner : Icon(icon),
        label: Text(label),
      );

  Widget _statusText(String text, {required bool ok}) {
    final t = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Text(text,
          style: t.textTheme.bodySmall?.copyWith(color: ok ? Colors.green.shade700 : t.colorScheme.error)),
    );
  }

  List<Widget> _parallelSlider(int value, {required int max, required ValueChanged<int> onChanged}) => [
        Text('Sheets checked at the same time: $value'),
        Slider(
          value: value.toDouble(),
          min: 1,
          max: max.toDouble(),
          divisions: max - 1,
          label: '$value',
          onChanged: (v) => _update(() => onChanged(v.round())),
        ),
      ];
}
