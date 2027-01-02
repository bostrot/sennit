import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_mcp/weft_mcp.dart';

import '../../app/companion_tool_texts.dart';
import '../../app/companion_tools_providers.dart';
import '../../app/localisation.dart';
import '../../app/stores.dart';
import '../../services/companion/companion_tools.dart';
import 'settings_section.dart';
import '../../app/secret_on_screen.dart';

/// An MCP server for the companion: added when [serverId] is null, else
/// changed or removed.
///
/// Nothing is stored before the server answered as an MCP server: a tested
/// connection is what "Save" saves.
class CompanionServerScreen extends ConsumerStatefulWidget {
  const CompanionServerScreen({super.key, this.serverId});

  final String? serverId;

  @override
  ConsumerState<CompanionServerScreen> createState() =>
      _CompanionServerScreenState();
}

class _CompanionServerScreenState extends ConsumerState<CompanionServerScreen> {
  // l10n-ignore: an example address.
  static const _exampleUrl = 'https://mcp.example.com/mcp';

  final _name = TextEditingController();
  final _url = TextEditingController();
  final _token = TextEditingController();
  late String? _id = widget.serverId;

  /// Ends a request still running when the page closes.
  final _closed = Completer<void>();
  bool _busy = false;

  /// What the last test said, and whether it went well.
  ({String text, bool ok})? _result;

  @override
  void initState() {
    super.initState();
    if (_id != null) unawaited(_load());
  }

  @override
  void dispose() {
    _closed.complete();
    _name.dispose();
    _url.dispose();
    _token.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final id = _id!;
    _name.text = ref.read(companionToolSettingsProvider).server(id)?.name ?? '';
    final secret = await CompanionServerSecret.read(
      ref.read(storesProvider).secrets,
      id,
    );
    if (!mounted || secret == null) return;
    setState(() {
      _url.text = secret.url;
      _token.text = secret.token;
    });
  }

  McpUrlProblem? get _problem => checkMcpServerUrl(_url.text);

  bool get _plainHttp =>
      _problem == null && Uri.parse(_url.text.trim()).scheme == 'http';

  static String _newId() {
    final rng = Random.secure();
    return [
      for (var i = 0; i < 8; i++)
        rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
  }

  /// Asks the server for its tools and, when it answers, stores it.
  Future<void> _connect() async {
    if (_busy) return;
    final secret = CompanionServerSecret(
      url: _url.text.trim(),
      token: _token.text.trim(),
    );
    final client = secret.open(ref.read(companionServerHttpProvider));
    if (client == null) return;
    setState(() {
      _busy = true;
      _result = null;
    });
    ({String text, bool ok}) result;
    try {
      final tools = await client.listTools(cancel: _closed.future);
      if (!mounted) return;
      final l10n = context.l10n;
      final secrets = ref.read(storesProvider).secrets;
      final id = _id ?? _newId();
      final before = await CompanionServerSecret.read(secrets, id);
      await secret.write(secrets, id);
      if (!mounted) return;
      final uri = Uri.parse(secret.url);
      final typed = companionVisibleText(_name.text);
      changeCompanionTools(ref, (s) {
        // Another address is another server: what was allowed was said about
        // the old one.
        final known = before?.url == secret.url ? s.server(id) : null;
        final server =
            known ??
            CompanionToolServer(
              id: id,
              name: '',
              host: '',
              on: s.server(id)?.on ?? true,
            );
        return s.withServer(
          server
              .copyWith(name: typed.isEmpty ? uri.host : typed, host: uri.host)
              .listing(tools),
        );
      });
      _id = id;
      if (typed.isEmpty) _name.text = uri.host;
      result = (text: l10n.companionServerConnected(tools.length), ok: true);
    } on McpClientException catch (error) {
      if (!mounted) return;
      result = (
        text: companionServerFailure(context.l10n, error.failure),
        ok: false,
      );
    } on Object catch (error) {
      debugPrint('weft: companion: server test failed (${error.runtimeType})');
      if (!mounted) return;
      result = (text: context.l10n.companionServerUnreachable, ok: false);
    } finally {
      client.close();
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _result = result;
    });
  }

  Future<void> _remove(CompanionToolServer server) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          context.l10n.companionServerRemoveConfirm(
            companionVisibleText(server.name),
          ),
        ),
        content: Text(context.l10n.companionServerRemoveBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.l10n.commonCancel),
          ),
          FilledButton(
            key: const ValueKey('companion-server-remove-confirm'),
            style: FilledButton.styleFrom(
              backgroundColor: context.colors.error,
              foregroundColor: context.colors.onError,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.l10n.commonDelete),
          ),
        ],
      ),
    );
    if (!(sure ?? false) || !mounted) return;
    final secrets = ref.read(storesProvider).secrets;
    changeCompanionTools(ref, (s) => s.withoutServer(server.id));
    Navigator.of(context).pop();
    await CompanionServerSecret.forget(secrets, server.id);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final id = _id;
    final server = id == null
        ? null
        : ref.watch(companionToolSettingsProvider).server(id);
    final typed = _url.text.trim().isNotEmpty;
    final problem = typed ? _problem : null;
    final muted = context.text.bodySmall?.copyWith(
      color: context.colors.onSurfaceVariant,
    );

    void edit(CompanionServerTool tool) => changeCompanionTools(ref, (s) {
      final now = s.server(id!);
      return now == null ? s : s.withServer(now.withTool(tool));
    });

    return Scaffold(
      appBar: WeftAppBar(
        title: Text(
          server == null ? l10n.companionServerAdd : l10n.settingsMcpTitle,
        ),
      ),
      body: WeftReadingPane(
        child: SettingsList(
          padding: const EdgeInsets.only(bottom: WeftSpace.xxl),
          children: [
            Padding(
              padding: const EdgeInsets.all(WeftSpace.lg),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ShortText(
                    l10n.companionServerIntro,
                    more: l10n.companionServerMore,
                    style: muted,
                    below: WeftSpace.lg,
                  ),
                  TextField(
                    key: const ValueKey('companion-server-name'),
                    controller: _name,
                    maxLength: 40,
                    textInputAction: TextInputAction.next,
                    inputFormatters: const [TabMovesFocusFormatter()],
                    decoration: InputDecoration(
                      labelText: l10n.companionNameTitle,
                      counterText: '',
                    ),
                  ),
                  const SizedBox(height: WeftSpace.md),
                  TextField(
                    key: const ValueKey('companion-server-url'),
                    controller: _url,
                    autocorrect: false,
                    enableSuggestions: false,
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.next,
                    inputFormatters: const [TabMovesFocusFormatter()],
                    onChanged: (_) => setState(() => _result = null),
                    decoration: InputDecoration(
                      labelText: l10n.companionServerUrl,
                      hintText: _exampleUrl,
                      errorMaxLines: 3,
                      errorText: switch (problem) {
                        null => null,
                        McpUrlProblem.invalid => l10n.companionServerUrlInvalid,
                        McpUrlProblem.insecure =>
                          l10n.companionServerUrlInsecure,
                      },
                    ),
                  ),
                  const SizedBox(height: WeftSpace.md),
                  SecretOnScreen(
                    child: TextField(
                      key: const ValueKey('companion-server-token'),
                      controller: _token,
                      obscureText: true,
                      autocorrect: false,
                      enableSuggestions: false,
                      inputFormatters: const [TabMovesFocusFormatter()],
                      onChanged: (_) => setState(() => _result = null),
                      decoration: InputDecoration(
                        labelText: l10n.companionServerToken,
                        helperText: l10n.companionServerTokenHelp,
                        helperMaxLines: 3,
                      ),
                    ),
                  ),
                  if (typed && _plainHttp) ...[
                    const SizedBox(height: WeftSpace.md),
                    PrivacyNotice(message: l10n.companionServerHttpWarning),
                  ],
                  const SizedBox(height: WeftSpace.lg),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: FilledButton.icon(
                      key: const ValueKey('companion-server-connect'),
                      onPressed: _busy || !typed || problem != null
                          ? null
                          : () => unawaited(_connect()),
                      icon: _busy
                          ? const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.power_rounded),
                      label: Text(l10n.companionServerConnect),
                    ),
                  ),
                  if (_result case final result?) ...[
                    const SizedBox(height: WeftSpace.md),
                    Semantics(
                      liveRegion: true,
                      child: Row(
                        key: const ValueKey('companion-server-result'),
                        children: [
                          Icon(
                            result.ok
                                ? Icons.check_circle_outline_rounded
                                : Icons.error_outline_rounded,
                            color: result.ok
                                ? context.colors.primary
                                : context.colors.error,
                          ),
                          const SizedBox(width: WeftSpace.sm),
                          Expanded(child: Text(result.text)),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (server != null) ...[
              SwitchListTile(
                key: const ValueKey('companion-server-on'),
                title: Text(l10n.companionServerOn),
                value: server.on,
                onChanged: (on) => changeCompanionTools(ref, (s) {
                  final now = s.server(server.id);
                  return now == null ? s : s.withServer(now.copyWith(on: on));
                }),
              ),
              const Divider(height: WeftSpace.xl),
              SettingsSectionHeader(
                inset: true,
                title: l10n.companionToolsTitle,
                subtitle: server.tools.isEmpty
                    ? l10n.companionServerNoTools
                    : l10n.companionServerToolsBody,
              ),
              for (final tool in server.tools)
                _ToolTile(tool: tool, onChanged: edit),
              const Divider(height: WeftSpace.xl),
              ListTile(
                key: const ValueKey('companion-server-remove'),
                leading: Icon(
                  Icons.delete_outline_rounded,
                  color: context.colors.error,
                ),
                title: Text(
                  l10n.companionServerRemove,
                  style: TextStyle(color: context.colors.error),
                ),
                onTap: () => unawaited(_remove(server)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ToolTile extends StatelessWidget {
  const _ToolTile({required this.tool, required this.onChanged});

  final CompanionServerTool tool;
  final ValueChanged<CompanionServerTool> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final description = companionVisibleText(tool.description);
    return Column(
      children: [
        SwitchListTile(
          key: ValueKey('companion-tool-${tool.name}'),
          title: Text(companionVisibleText(tool.label)),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (description.isNotEmpty)
                Text(description, maxLines: 4, overflow: TextOverflow.ellipsis),
              if (tool.readOnlyHint) Text(l10n.companionServerToolReadOnly),
              if (tool.changed)
                Text(
                  l10n.companionServerToolChanged,
                  style: TextStyle(color: context.colors.error),
                ),
            ],
          ),
          value: tool.on,
          // Off and on again starts over: asking.
          onChanged: (on) =>
              onChanged(tool.copyWith(on: on, allowed: false, changed: false)),
        ),
        if (tool.on)
          Padding(
            padding: const EdgeInsetsDirectional.only(start: WeftSpace.lg),
            child: CheckboxListTile(
              key: ValueKey('companion-tool-allow-${tool.name}'),
              dense: true,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(l10n.companionServerToolAllow),
              value: tool.allowed,
              onChanged: (allowed) => onChanged(
                tool.copyWith(allowed: allowed ?? false, changed: false),
              ),
            ),
          ),
      ],
    );
  }
}
