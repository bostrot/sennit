import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_sync/weft_sync.dart' show SyncPolicy;

import '../localisation.dart';
import 'setting_control.dart';
import 'setting_text.dart';

/// What an AI or a program may do with a setting.
enum SettingRisk {
  /// How Sennit looks, sounds and sorts: changed when the user asks, with a
  /// way back.
  harmless,

  /// Others notice it, or it is about privacy: changed only after the user's
  /// tap in Sennit, every time, whatever else is allowed.
  confirm,

  /// Never. The user is led to its page.
  never,
}

/// Where a setting lives, for the button that leads there.
enum SettingPage {
  settings,
  chats,
  privacy,
  networks,
  appearance,
  mainScreen,
  notifications,
  replyReminders,
  occasions,
  storage,
  linkPreviews,
  surfaces,
  ai,
  aiFeatures,
  aiAdvanced,
  aiPrivacy,
  personMemory,
  autoReply,
  quickMessages,
  companion,
  calendar,
  messengers,
  integrations,
  devices,
  deviceSync,
  security,
  backup,
  appLock,
  sennitWeb,
  mcp,
  sms,
  updates,
  discover,
  pro,
  profilePicture,
  deleteAccount,
}

/// Opens a page of the settings. A port, so that a card in the companion's
/// chat does not import them: `main.dart` puts them behind it.
final settingPageOpenerProvider =
    Provider<void Function(BuildContext context, SettingPage page)>(
      (ref) => (_, _) {},
    );

/// What a setting is stored as, where its value alone does not say all of it:
/// what goes along with it, and "not chosen".
@immutable
class SettingKeep {
  const SettingKeep(this.read, this.putBack);

  /// All of it as JSON, before a change.
  final Map<String, Object?> Function(Ref ref, String? chatId) read;

  /// Stores [read]'s answer again. False when it could not.
  final FutureOr<bool> Function(
    Ref ref,
    Map<String, Object?> kept,
    String? chatId,
  )
  putBack;
}

/// One setting, as an AI or a program knows it.
///
/// There is no default for [risk]: whoever adds a setting decides.
@immutable
class SettingSpec {
  const SettingSpec(
    this.id, {
    required this.risk,
    required this.page,
    required this.name,
    this.about,
    this.keys = const [],
    this.words = '',
    this.control,
    this.perChat = false,
    this.available,
    this.tapFor,
    this.brings,
    this.keep,
    this.silences = false,
  }) : assert(
         risk != SettingRisk.never || control == null,
         'nothing can write a setting that is never changed',
       );

  /// What the tools call it.
  final String id;
  final SettingRisk risk;
  final SettingPage page;

  /// Its name and what it does, as the settings pages say them.
  final String Function(AppL10n l10n) name;
  final String Function(AppL10n l10n)? about;

  /// What it is stored under: a settings key, or `key#field` for one field
  /// of a stored object, or `key.` for all keys that start like that.
  final List<String> keys;

  /// What else people call it, in any language, parted by `|`.
  final String words;

  /// How it is changed; null when only its page can.
  final SettingControl? control;

  /// Whether it is about one chat.
  final bool perChat;

  /// Whether this device has it, where not every one does.
  final bool Function(Ref ref)? available;

  /// The values that need the user's tap although the setting is
  /// [SettingRisk.harmless]; null when none does.
  final bool Function(Ref ref, Object value)? tapFor;

  /// What else starts with a value, because of another setting: that
  /// something is sent, shared or read by an AI. The card says it.
  final String? Function(Ref ref, AppL10n l10n, Object value)? brings;

  /// All that is stored, when undoing takes more than the value.
  final SettingKeep? keep;

  /// Whether it makes messages silent for a time: several such changes are
  /// counted together.
  final bool silences;

  bool get changeable => control != null && risk != SettingRisk.never;

  /// The key its value is stored under, when it has one of its own: then
  /// "never chosen" can be told from a choice, and be put back.
  String? get ownKey =>
      keys.isNotEmpty && !keys.first.contains('#') ? keys.first : null;

  /// Where a change counts.
  String get scope => perChat
      ? 'one chat'
      : keys.isNotEmpty && SyncPolicy.syncsSetting(keys.first.split('#').first)
      ? "all the user's devices that sync"
      : 'this device';

  /// How well [text] names it, from 0 to 1.
  double namedIn(String text) {
    if (saysAnyOf(text, words)) return 1;
    var best = 0.0;
    for (final l10n in settingLanguages) {
      final title = name(l10n);
      var part = phraseIn(title, text);
      // Half of a two-word name is a word that many settings share.
      if (part < 1 && tellingWords(title) < 3) part = 0;
      if (part > best) best = part;
    }
    return best;
  }

  /// Whether [text] says that this setting is meant, and not merely one of
  /// its words. [value] counts as well where it is a name of its own:
  /// "switch to Bold".
  bool isMeantBy(String text, {Object? value}) {
    if (namedIn(text) >= 0.6) return true;
    final control = this.control;
    return control is ChoiceControl &&
        control.options.any((o) => o.id == value && o.namedIn(text));
  }
}
