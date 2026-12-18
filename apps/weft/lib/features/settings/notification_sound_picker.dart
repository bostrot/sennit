import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/localisation.dart';
import '../../app/notification_providers.dart';
import '../../services/notifications/notification_sounds.dart';

/// A file the user picked: where it is now, and what it was called.
typedef PickedSoundFile = ({String path, String name});

/// Opens the system's file picker for a sound. Overridden in tests.
final soundFilePickerProvider = Provider<Future<PickedSoundFile?> Function()>(
  (ref) => pickSoundFile,
);

/// The system's file picker, for the types this platform plays.
Future<PickedSoundFile?> pickSoundFile() async {
  final darwin = customSoundSupport == CustomSoundSupport.named;
  final file = await openFile(
    acceptedTypeGroups: [
      XTypeGroup(
        label: weftPlatformL10n().messageKindAudio,
        extensions: notificationSoundExtensions,
        mimeTypes: const ['audio/*'],
        uniformTypeIdentifiers: darwin
            ? const [
                'com.microsoft.waveform-audio',
                'public.aiff-audio',
                'public.aifc-audio',
                'com.apple.coreaudio-format',
              ]
            : const ['public.audio'],
      ),
    ],
  );
  return file == null ? null : (path: file.path, name: file.name);
}

/// Lets the user pick a sound file, keeps it, and returns its name; null when
/// they cancelled or the file cannot be used — then a snack bar says why.
Future<String?> chooseNotificationSound(
  BuildContext context,
  WidgetRef ref,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final l10n = context.l10n;
  final picked = await ref.read(soundFilePickerProvider)();
  if (picked == null) return null;
  final library = await ref.read(notificationSoundLibraryProvider.future);
  if (library == null) return null;
  final result = await library.import(picked.path, fileName: picked.name);
  final error = result.error;
  if (error != null) {
    final message = switch (error) {
      SoundImportError.unsupportedType => l10n.soundFileUnsupported,
      SoundImportError.tooLarge => l10n.soundFileTooLarge(
        kMaxNotificationSoundBytes ~/ (1024 * 1024),
      ),
      SoundImportError.tooLong => l10n.soundFileTooLong(
        kMaxNotificationSoundLength.inSeconds,
      ),
      SoundImportError.unreadable => l10n.soundFileUnreadable,
    };
    messenger?.showSnackBar(SnackBar(content: Text(message)));
    return null;
  }
  return result.sound?.name;
}

/// The kept file called [name], or null when it is gone.
NotificationSoundFile? resolvedSound(WidgetRef ref, String? name) {
  if (name == null) return null;
  return ref.watch(notificationSoundLibraryProvider).value?.resolve(name);
}

/// What a picked sound reads as: its name, or that its file is gone.
String? soundSubtitle(BuildContext context, WidgetRef ref, String? name) {
  if (name == null) return null;
  final library = ref.watch(notificationSoundLibraryProvider).value;
  if (library != null && library.resolve(name) == null) {
    return context.l10n.soundFileMissing;
  }
  return null;
}

/// Plays or stops [sound], for the user to hear what they picked.
class SoundPreviewButton extends StatelessWidget {
  const SoundPreviewButton({required this.sound, super.key});

  final NotificationSoundFile sound;

  @override
  Widget build(BuildContext context) {
    final player = NotificationSoundPlayer.instance;
    return ValueListenableBuilder<String?>(
      valueListenable: player.playing,
      builder: (context, playing, _) {
        final isPlaying = playing == sound.path;
        return IconButton(
          tooltip: isPlaying ? context.l10n.soundStop : context.l10n.soundPlay,
          icon: Icon(
            isPlaying ? Icons.stop_circle_outlined : Icons.play_circle_outline,
          ),
          onPressed: () => unawaited(player.toggle(sound.path)),
        );
      },
    );
  }
}

/// "Choose sound file", with the types and the length this platform takes.
class ChooseSoundFileTile extends ConsumerWidget {
  const ChooseSoundFileTile({required this.onChosen, super.key});

  final void Function(String name) onChosen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListTile(
      leading: const Icon(Icons.audio_file_outlined),
      title: Text(context.l10n.soundChooseFile),
      subtitle: Text(
        context.l10n.soundChooseFileSubtitle(
          notificationSoundExtensions
              .where((ext) => ext != 'aif')
              .map((ext) => ext.toUpperCase())
              .join(', '),
          kMaxNotificationSoundLength.inSeconds,
        ),
      ),
      onTap: () async {
        final name = await chooseNotificationSound(context, ref);
        if (name != null) onChosen(name);
      },
    );
  }
}

/// The sound every chat's messages play: the system's, or a file the user
/// picked. In the notification settings.
class NotificationSoundTile extends ConsumerWidget {
  const NotificationSoundTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sound = ref.watch(notificationPolicyProvider.select((p) => p.sound));
    return ListTile(
      title: Text(context.l10n.chatSoundTitle),
      subtitle: Text(
        sound == null
            ? context.l10n.chatSoundDefault
            : soundSubtitle(context, ref, sound) ??
                  notificationSoundLabel(sound),
      ),
      trailing: const Icon(Icons.chevron_right_rounded),
      contentPadding: EdgeInsets.zero,
      onTap: () => showWeftPanel<void>(
        context: context,
        showDragHandle: true,
        builder: (context) => const _NotificationSoundSheet(),
      ),
    );
  }
}

class _NotificationSoundSheet extends ConsumerWidget {
  const _NotificationSoundSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final sound = ref.watch(notificationPolicyProvider.select((p) => p.sound));
    final file = resolvedSound(ref, sound);
    final notifier = ref.read(notificationPolicyProvider.notifier);

    void set(String? name) {
      notifier.setSound(name);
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
            RadioGroup<String?>(
              groupValue: sound,
              onChanged: set,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  RadioListTile<String?>(
                    value: null,
                    title: Text(l10n.chatSoundDefault),
                  ),
                  if (sound != null)
                    RadioListTile<String?>(
                      value: sound,
                      title: Text(notificationSoundLabel(sound)),
                      subtitle: switch (soundSubtitle(context, ref, sound)) {
                        final text? => Text(text),
                        null => null,
                      },
                      secondary: file == null
                          ? null
                          : SoundPreviewButton(sound: file),
                    ),
                ],
              ),
            ),
            ChooseSoundFileTile(onChosen: set),
            if (sound != null)
              ListTile(
                leading: const Icon(Icons.restart_alt_rounded),
                title: Text(l10n.soundResetDefault),
                onTap: () => set(null),
              ),
          ],
        ),
      ),
    );
  }
}
