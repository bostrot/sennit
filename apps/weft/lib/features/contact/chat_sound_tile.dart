import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/localisation.dart';
import '../../app/notification_providers.dart';
import '../../services/notifications/chat_sound_settings.dart';
import '../../services/notifications/notification_sounds.dart';
import '../settings/notification_sound_picker.dart';

/// How one chat's notifications sound: as every chat's, with a sound file of
/// its own, or shown without a sound.
///
/// Silent and a sound file are Sennit's own and work everywhere Sennit
/// notifies. On Android a chat without its own file can also have a sound
/// picked in the system's settings for the conversation, which the sheet
/// opens rather than keeping a second copy of that choice here.
class ChatSoundTile extends ConsumerWidget {
  const ChatSoundTile({required this.chat, super.key});

  final Chat chat;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final override = ref.watch(
      notificationPolicyProvider.select((p) => p.overrideFor(chat.id)),
    );
    final sound = override.sound;
    return ListTile(
      leading: Icon(
        override.silent ? Icons.volume_off_outlined : Icons.volume_up_outlined,
      ),
      title: Text(context.l10n.chatSoundTitle),
      subtitle: Text(
        override.silent
            ? context.l10n.chatSoundSilent
            : sound != null
            ? soundSubtitle(context, ref, sound) ??
                  notificationSoundLabel(sound)
            : context.l10n.chatSoundDefault,
      ),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () => showWeftPanel<void>(
        context: context,
        showDragHandle: true,
        builder: (context) => _ChatSoundSheet(chat: chat),
      ),
    );
  }
}

/// The sheet's three choices.
enum _ChatSound { standard, file, silent }

class _ChatSoundSheet extends ConsumerWidget {
  const _ChatSoundSheet({required this.chat});

  final Chat chat;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final policy = ref.watch(notificationPolicyProvider);
    final override = policy.overrideFor(chat.id);
    final sound = override.sound;
    final file = resolvedSound(ref, sound);
    final allChats = policy.sound;
    final choice = override.silent
        ? _ChatSound.silent
        : sound != null
        ? _ChatSound.file
        : _ChatSound.standard;

    void apply({required bool silent, required String? name}) {
      final notifier = ref.read(notificationPolicyProvider.notifier);
      final current = ref.read(notificationPolicyProvider);
      notifier.update(
        current.withChatOverride(
          chat.id,
          current.overrideFor(chat.id).copyWith(silent: silent, sound: name),
        ),
      );
      unawaited(tidyNotificationSounds(ref));
    }

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.only(bottom: WeftSpace.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: WeftSpace.lg),
              child: Text(
                l10n.chatSoundTitle,
                style: context.text.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(height: WeftSpace.sm),
            RadioGroup<_ChatSound>(
              groupValue: choice,
              onChanged: (next) => switch (next) {
                _ChatSound.standard => apply(silent: false, name: null),
                // The file stays picked while the chat is silent, so going
                // back to it needs no second pick.
                _ChatSound.file => apply(silent: false, name: sound),
                _ChatSound.silent => apply(silent: true, name: sound),
                null => null,
              },
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  RadioListTile<_ChatSound>(
                    value: _ChatSound.standard,
                    title: Text(l10n.chatSoundDefault),
                    subtitle: allChats == null
                        ? null
                        : Text(
                            l10n.chatSoundAllChats(
                              notificationSoundLabel(allChats),
                            ),
                          ),
                  ),
                  if (sound != null)
                    RadioListTile<_ChatSound>(
                      value: _ChatSound.file,
                      title: Text(notificationSoundLabel(sound)),
                      subtitle: switch (soundSubtitle(context, ref, sound)) {
                        final text? => Text(text),
                        null => null,
                      },
                      secondary: file == null
                          ? null
                          : SoundPreviewButton(sound: file),
                    ),
                  RadioListTile<_ChatSound>(
                    value: _ChatSound.silent,
                    title: Text(l10n.chatSoundSilent),
                    subtitle: Text(l10n.chatSoundSilentSubtitle),
                  ),
                ],
              ),
            ),
            if (canChooseSoundFile)
              ChooseSoundFileTile(
                onChosen: (name) => apply(silent: false, name: name),
              ),
            if (sound != null || override.silent)
              ListTile(
                leading: const Icon(Icons.restart_alt_rounded),
                title: Text(l10n.soundResetDefault),
                onTap: () => apply(silent: false, name: null),
              ),
            // A chat with a file of its own posts on that file's channel, so
            // the system's page for the conversation would not change it.
            if (canChooseChatSound && policy.soundFor(chat.id) == null)
              ListTile(
                leading: const Icon(Icons.music_note_outlined),
                title: Text(l10n.chatSoundChoose),
                subtitle: Text(l10n.chatSoundChooseSubtitle),
                trailing: const Icon(Icons.open_in_new_rounded),
                onTap: () => openChatSoundSettings(chat),
              ),
          ],
        ),
      ),
    );
  }
}
