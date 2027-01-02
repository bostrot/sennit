import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/a11y.dart' show showWeftMessage;
import '../../app/ai_features.dart';
import '../../app/localisation.dart';
import '../../app/show_more.dart';
import '../../app/stores.dart';
import '../../services/ai/ai_binding.dart';
import 'ai_features_screen.dart' show aiFeatureTitle;

/// Advanced: one feature's prompt, to read, rewrite or put back.
///
/// The field opens on what runs now — the user's text, or the built-in one —
/// and is checked as it is typed ([validateAiPrompt]): a text that lost a
/// placeholder the feature fills in, or a word its answer is read by, cannot
/// be saved, and says which. A stored text that cannot be used (another
/// build's, or synced from one) is never sent; the built-in one runs and
/// this screen says so.
class AiPromptScreen extends ConsumerStatefulWidget {
  const AiPromptScreen({super.key, required this.feature});

  /// A feature with a [AiFeatureSwitch.prompt].
  final AiFeatureSwitch feature;

  @override
  ConsumerState<AiPromptScreen> createState() => _AiPromptScreenState();
}

class _AiPromptScreenState extends ConsumerState<AiPromptScreen> {
  late final TextEditingController _text;
  AiPromptProblem? _problem;

  AiPrompt get _prompt => widget.feature.prompt!;

  @override
  void initState() {
    super.initState();
    final stored = storedAiPrompt(
      ref.read(storesProvider).settings.aiPrompts,
      _prompt,
    );
    _text = TextEditingController(text: stored ?? _prompt.defaultTemplate);
    _problem = validateAiPrompt(_prompt, _text.text);
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _changed(String text) =>
      setState(() => _problem = validateAiPrompt(_prompt, text));

  void _insert(String placeholder) {
    final value = _text.value;
    final selection = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    final text = value.text.replaceRange(
      selection.start,
      selection.end,
      placeholder,
    );
    _text.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(
        offset: selection.start + placeholder.length,
      ),
    );
    _changed(text);
  }

  void _save() {
    final problem = saveAiPrompt(
      ref.read(storesProvider).settings.aiPrompts,
      _prompt,
      _text.text,
    );
    if (problem != null) {
      setState(() => _problem = problem);
      return;
    }
    ref.read(settingsRevisionProvider.notifier).bump();
    showWeftMessage(context, context.l10n.aiPromptSaved);
  }

  void _reset() {
    resetAiPrompt(ref.read(storesProvider).settings.aiPrompts, _prompt);
    ref.read(settingsRevisionProvider.notifier).bump();
    _text.text = _prompt.defaultTemplate;
    _changed(_text.text);
    showWeftMessage(context, context.l10n.aiPromptResetDone);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    ref.watch(settingsRevisionProvider);
    final settings = ref.watch(storesProvider).settings;
    final stored = storedAiPrompt(settings.aiPrompts, _prompt);
    final storedProblem = stored == null
        ? null
        : validateAiPrompt(_prompt, stored);
    final muted = context.text.bodySmall?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    final mono = context.text.bodyMedium?.copyWith(fontFamily: 'monospace');

    Widget chip(String name, {required bool required}) {
      final label = '{{$name}}';
      return Tooltip(
        message: aiPromptPlaceholderHelp(l10n, name),
        child: ActionChip(
          key: ValueKey('ai-prompt-insert-$name'),
          avatar: Icon(
            required ? Icons.lock_outline_rounded : Icons.add_rounded,
            size: 16,
          ),
          label: Text(label),
          onPressed: () => _insert(label),
        ),
      );
    }

    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.aiPromptEditorTitle)),
      body: WeftReadingPane(
        child: ListView(
          padding: const EdgeInsets.all(WeftSpace.lg),
          children: [
            Text(
              aiFeatureTitle(l10n, widget.feature),
              style: context.text.titleMedium,
            ),
            const SizedBox(height: WeftSpace.xs),
            ShortText(
              l10n.aiPromptEditorIntro,
              more: l10n.aiPromptEditorMore,
              style: muted,
            ),
            if (storedProblem != null) ...[
              const SizedBox(height: WeftSpace.md),
              Card(
                key: const ValueKey('ai-prompt-broken'),
                color: context.colors.errorContainer,
                margin: EdgeInsets.zero,
                child: Padding(
                  padding: const EdgeInsets.all(WeftSpace.md),
                  child: DefaultTextStyle.merge(
                    style: TextStyle(color: context.colors.onErrorContainer),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(l10n.aiPromptStatusBroken),
                        Text(aiPromptProblemText(l10n, storedProblem)),
                      ],
                    ),
                  ),
                ),
              ),
            ],
            if (_prompt.placeholders.isNotEmpty) ...[
              const SizedBox(height: WeftSpace.lg),
              Text(
                l10n.aiPromptPlaceholdersTitle,
                style: context.text.labelLarge,
              ),
              const SizedBox(height: WeftSpace.xs),
              Wrap(
                spacing: WeftSpace.sm,
                runSpacing: WeftSpace.xs,
                children: [
                  for (final name in _prompt.required)
                    chip(name, required: true),
                  for (final name in _prompt.optional)
                    chip(name, required: false),
                ],
              ),
              const SizedBox(height: WeftSpace.xs),
              for (final name in _prompt.placeholders)
                _PlaceholderLine(
                  name: name,
                  help: aiPromptPlaceholderHelp(l10n, name),
                  required: _prompt.required.contains(name),
                  style: muted,
                ),
            ],
            if (_prompt.format.isNotEmpty) ...[
              const SizedBox(height: WeftSpace.md),
              Text(l10n.aiPromptFormatTitle, style: context.text.labelLarge),
              const SizedBox(height: WeftSpace.xs),
              Text(_prompt.format.join('   '), style: mono),
            ],
            const SizedBox(height: WeftSpace.lg),
            TextField(
              key: const ValueKey('ai-prompt-field'),
              controller: _text,
              textCapitalization: TextCapitalization.sentences,
              onChanged: _changed,
              inputFormatters: const [TabMovesFocusFormatter()],
              minLines: 8,
              maxLines: 24,
              style: mono,
              decoration: InputDecoration(
                border: const OutlineInputBorder(),
                errorText: _problem == null
                    ? null
                    : aiPromptProblemText(l10n, _problem!),
                errorMaxLines: 3,
              ),
            ),
            const SizedBox(height: WeftSpace.md),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: WeftSpace.sm,
              children: [
                TextButton.icon(
                  key: const ValueKey('ai-prompt-reset'),
                  onPressed:
                      stored == null && _text.text == _prompt.defaultTemplate
                      ? null
                      : _reset,
                  icon: const Icon(Icons.restart_alt_rounded),
                  label: Text(l10n.aiPromptReset),
                ),
                FilledButton(
                  key: const ValueKey('ai-prompt-save'),
                  onPressed: _problem == null ? _save : null,
                  child: Text(l10n.commonSave),
                ),
              ],
            ),
            const SizedBox(height: WeftSpace.md),
            ExpansionTile(
              key: const ValueKey('ai-prompt-default'),
              tilePadding: EdgeInsets.zero,
              title: Text(l10n.aiPromptStatusBuiltIn),
              children: [
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: SelectableText(_prompt.defaultTemplate, style: mono),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// One placeholder and what the app puts there, marked when it must stay.
class _PlaceholderLine extends StatelessWidget {
  const _PlaceholderLine({
    required this.name,
    required this.help,
    required this.required,
    this.style,
  });

  final String name;
  final String help;
  final bool required;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final parts = [
      '{{$name}}',
      help,
      if (required) context.l10n.aiPromptRequired,
    ];
    return Text(parts.join(' · '), style: style);
  }
}

/// [problem], said so the user knows what to put back.
String aiPromptProblemText(AppL10n l10n, AiPromptProblem problem) =>
    switch (problem.kind) {
      AiPromptProblemKind.empty => l10n.aiPromptErrorEmpty,
      AiPromptProblemKind.tooLong => l10n.aiPromptErrorTooLong(
        kAiPromptMaxChars,
      ),
      AiPromptProblemKind.missingPlaceholder =>
        l10n.aiPromptErrorMissingPlaceholder(problem.detail),
      AiPromptProblemKind.unknownPlaceholder =>
        l10n.aiPromptErrorUnknownPlaceholder(problem.detail),
      AiPromptProblemKind.missingFormat => l10n.aiPromptErrorMissingFormat(
        problem.detail,
      ),
    };

/// What the app puts where placeholder [name] stands.
String aiPromptPlaceholderHelp(AppL10n l10n, String name) => switch (name) {
  'calendar' => l10n.aiPromptPlaceholderCalendar,
  'memory' => l10n.aiPromptPlaceholderMemory,
  'language' => l10n.aiPromptPlaceholderLanguage,
  'task' => l10n.aiPromptPlaceholderTask,
  'who' => l10n.aiPromptPlaceholderWho,
  'instruction' => l10n.aiPromptPlaceholderInstruction,
  'chat' => l10n.aiPromptPlaceholderChat,
  'earlier' => l10n.aiPromptPlaceholderEarlier,
  'app_language' => l10n.aiPromptPlaceholderAppLanguage,
  'occasion' => l10n.aiPromptPlaceholderOccasion,
  'name' => l10n.aiPromptPlaceholderName,
  'personality' => l10n.aiPromptPlaceholderPersonality,
  _ => name,
};
