import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/ai_features.dart';
import '../../app/companion_mode_picker.dart';
import '../../app/companion_tools_providers.dart';
import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../../services/companion/companion_tools.dart';
import 'companion_server_screen.dart';
import 'excluded_chats_list.dart';
import 'settings_section.dart';

/// What the companion may use besides talking: Sennit, the servers the user
/// added, and how much it asks first.
class CompanionToolsSection extends ConsumerWidget
    implements SettingsOwnGroups {
  const CompanionToolsSection({super.key, required this.name});

  final String name;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final settings = ref.watch(companionToolSettingsProvider);

    void change(CompanionToolSettings Function(CompanionToolSettings) edit) {
      final had = ref.read(companionToolSettingsProvider).any;
      changeCompanionTools(ref, edit);
      if (!had) _checkOnce(ref);
    }

    // With the rooms behind it now: see [CompanionToolSettings.trustedChats].
    void trust(String id, {required bool excluded}) {
      final rooms = [
        for (final chat in ref.read(chatsProvider).value ?? const <Chat>[])
          if (chat.id == id) ...chat.roomIds,
      ];
      change(
        (s) => s.copyWith(
          trustedChats: {
            for (final MapEntry(:key, :value) in s.trustedChats.entries)
              if (key != id) key: value,
            if (excluded && rooms.isNotEmpty) id: rooms.toSet(),
          },
        ),
      );
    }

    Future<void> openServer([CompanionToolServer? server]) async {
      final had = settings.any;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => CompanionServerScreen(serverId: server?.id),
        ),
      );
      if (!context.mounted) return;
      if (!had && ref.read(companionToolSettingsProvider).any) _checkOnce(ref);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: SettingsList.groups(context, [
        SettingsSectionHeader(
          title: l10n.companionToolsTitle,
          subtitle: l10n.companionToolsSubtitle(name),
          inset: true,
        ),
        if (settings.any) const _Support(),
        SwitchListTile(
          key: const ValueKey('companion-tools-read'),
          secondary: const Icon(Icons.manage_search_rounded),
          title: Text(l10n.companionToolsReadTitle),
          subtitle: Text(l10n.companionToolsReadBody),
          value: settings.read,
          onChanged: (on) => change((s) => s.copyWith(read: on)),
        ),
        if (settings.read)
          SwitchListTile(
            key: const ValueKey('companion-tools-encrypted'),
            secondary: const Icon(Icons.lock_open_rounded),
            title: Text(l10n.companionToolsEncryptedTitle),
            subtitle: Text(l10n.companionToolsEncryptedBody),
            value: settings.encryptedChats,
            onChanged: (on) => change((s) => s.copyWith(encryptedChats: on)),
          ),
        SwitchListTile(
          key: const ValueKey('companion-tools-write'),
          secondary: const Icon(Icons.send_outlined),
          title: Text(l10n.companionToolsWriteTitle),
          subtitle: Text(l10n.companionToolsWriteBody),
          value: settings.write,
          onChanged: (on) => change((s) => s.copyWith(write: on)),
        ),
        MoreTile(
          key: const ValueKey('companion-tools-settings'),
          leading: const Icon(Icons.tune_rounded),
          title: Text(l10n.companionToolsSettingsTitle),
          text: l10n.companionToolsSettingsBody,
          more: l10n.companionToolsSettingsMore,
          value: settings.changeSettings,
          onChanged: (on) => change((s) => s.copyWith(changeSettings: on)),
        ),
        if (settings.read || settings.write)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: WeftSpace.lg),
            child: ExcludedChatsRow(
              title: l10n.companionToolsExcludedTitle,
              explanation: l10n.companionToolsExcludedBody(name),
              more: l10n.companionToolsExcludedMore,
              excluded: companionToolSettingsProvider.select(
                (s) => s.excludedChats,
              ),
              onChanged: (id, {required excluded}) => change(
                (s) => s.copyWith(
                  excludedChats: excluded
                      ? {...s.excludedChats, id}
                      : ({...s.excludedChats}..remove(id)),
                ),
              ),
              icon: Icons.visibility_off_outlined,
              includeAgainTooltip: l10n.companionToolsIncludeAgain,
            ),
          ),
        const SizedBox(height: WeftSpace.md),
        SettingsSectionHeader(
          title: l10n.companionServersTitle,
          subtitle: l10n.companionServersBody(name),
          inset: true,
        ),
        for (final server in settings.servers)
          ListTile(
            key: ValueKey('companion-server-${server.id}'),
            leading: const Icon(Icons.dns_outlined),
            title: Text(
              companionVisibleText(server.name),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              server.on
                  ? l10n.companionServerToolsOn(
                      server.tools.where((t) => t.on).length,
                    )
                  : l10n.companionServerPaused,
            ),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => unawaited(openServer(server)),
          ),
        ListTile(
          key: const ValueKey('companion-server-add'),
          leading: const Icon(Icons.add_rounded),
          title: Text(l10n.companionServerAdd),
          onTap: () => unawaited(openServer()),
        ),
        const SizedBox(height: WeftSpace.md),
        SettingsSectionHeader(
          title: l10n.companionModeTitle,
          subtitle: l10n.companionModeSubtitle(name),
          inset: true,
        ),
        const CompanionModePicker(),
        if (settings.mode == CompanionToolMode.trusted)
          Padding(
            key: const ValueKey('companion-trusted'),
            padding: const EdgeInsets.symmetric(horizontal: WeftSpace.lg),
            child: ExcludedChatsRow(
              title: l10n.companionTrustedTitle,
              explanation: l10n.companionTrustedBody(name),
              excluded: companionToolSettingsProvider.select(
                (s) => s.trustedChats.keys.toSet(),
              ),
              onChanged: trust,
              icon: Icons.how_to_reg_outlined,
              includeAgainTooltip: l10n.companionTrustedRemove,
              empty: l10n.companionTrustedEmpty,
              pick: l10n.companionTrustedAdd,
            ),
          ),
      ]),
    );
  }

  /// Asks the model once whether it can use tools, unless that would cost
  /// one of the few free requests: then the first answer shows it.
  static void _checkOnce(WidgetRef ref) {
    if (ref.read(aiAbilitiesProvider).freeRequests) return;
    if (ref.read(companionToolSupportProvider) !=
        CompanionToolSupport.unknown) {
      return;
    }
    unawaited(ref.read(companionToolCheckProvider.notifier).run());
  }
}

/// Says when the chosen model cannot use any of this.
class _Support extends ConsumerWidget {
  const _Support();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final support = ref.watch(companionToolSupportProvider);
    final checking = ref.watch(companionToolCheckProvider);
    final free = ref.watch(aiAbilitiesProvider).freeRequests;
    final (String text, bool bad) = checking
        ? (l10n.companionToolsChecking, false)
        : switch (support) {
            CompanionToolSupport.unsupported => (
              l10n.companionToolsUnsupported,
              true,
            ),
            CompanionToolSupport.onDevice => (
              l10n.companionToolsOnDevice,
              true,
            ),
            CompanionToolSupport.works || CompanionToolSupport.unknown =>
              free ? (l10n.companionToolsFreeRequests, false) : ('', false),
          };
    if (text.isEmpty) return const SizedBox.shrink();
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(
        WeftSpace.lg,
        WeftSpace.xs,
        WeftSpace.lg,
        WeftSpace.sm,
      ),
      child: Container(
        key: const ValueKey('companion-tools-support'),
        padding: const EdgeInsets.all(WeftSpace.md),
        decoration: BoxDecoration(
          color: bad ? colors.errorContainer : colors.surfaceContainerHigh,
          borderRadius: WeftRadius.allMd,
        ),
        child: Row(
          children: [
            if (checking)
              const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              Icon(
                bad ? Icons.error_outline_rounded : Icons.info_outline_rounded,
                size: 20,
                color: bad ? colors.onErrorContainer : colors.onSurfaceVariant,
              ),
            const SizedBox(width: WeftSpace.md),
            Expanded(
              child: Text(
                text,
                style: context.text.bodySmall?.copyWith(
                  color: bad
                      ? colors.onErrorContainer
                      : colors.onSurfaceVariant,
                ),
              ),
            ),
            if (!checking && support == CompanionToolSupport.unsupported)
              TextButton(
                key: const ValueKey('companion-tools-check'),
                onPressed: () => unawaited(
                  ref.read(companionToolCheckProvider.notifier).run(),
                ),
                child: Text(l10n.companionToolsCheckAgain),
              ),
          ],
        ),
      ),
    );
  }
}
