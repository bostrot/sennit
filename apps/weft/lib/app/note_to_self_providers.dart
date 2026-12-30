import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';

import '../data/note_to_self.dart';
import 'localisation.dart';
import 'providers.dart';

/// Opens the chat with only oneself, or null where there is none to have: the
/// demo.
final noteToSelfOpenerProvider = Provider<NoteToSelfOpener?>((ref) {
  final repository = ref.watch(chatRepositoryProvider);
  return repository is NoteToSelfOpener ? repository as NoteToSelfOpener : null;
});

/// The user's own names, for finding the note to self by them.
final ownNamesProvider = FutureProvider.autoDispose<List<String>>((ref) async {
  return await ref.watch(noteToSelfOpenerProvider)?.ownNames() ?? const [];
});

/// The note to self called what it is in the app's language. The room's own
/// name is in the language of the device that made it.
List<Chat> nameNoteToSelf(List<Chat> chats) => chats.any((c) => c.isNoteToSelf)
    ? [
        for (final chat in chats)
          chat.isNoteToSelf
              ? chat.copyWith(title: weftPlatformL10n().noteToSelfTitle)
              : chat,
      ]
    : chats;
