import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:weft/app/ai_features.dart';
import 'package:weft/app/ai_settings/setting_catalogue.dart';
import 'package:weft/app/ai_settings/setting_changes.dart';
import 'package:weft/app/ai_settings/setting_control.dart';
import 'package:weft/app/ai_settings/setting_spec.dart';
import 'package:weft/app/ai_settings/setting_tools.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/notification_providers.dart';
import 'package:weft/features/settings/settings_search.dart';
import 'package:weft/services/companion/companion_tools.dart';
import 'package:weft_core/weft_core.dart' show SettingsEntry;
import 'package:weft_mcp/weft_mcp.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';

import 'support/companion_tools_fixtures.dart';

/// What is stored under a key like a setting's and is none: nobody decides
/// it on a page. A key that is neither here nor in the catalogue fails the
/// test, so that a new setting cannot be forgotten. Whoever adds one says in
/// `setting_catalogue.dart` what an AI may do with it.
const _notASetting = {
  'ai.prompt.': 'the ai_prompts entry: on their page only',
  'ai.person_memory_learn_log': 'when notes were made',
  'ai.sennit_ai_trial_offered': 'the day an offer was shown',
  'ai.todo_excluded': 'chats left out, one by one, in the chat itself',
  'ai.translate_language': 'the language picked last in a chat',
  'attention.': 'when a note was shown last',
  'auth.last_user_id': 'who signed in last',
  'billing.': 'what was bought: the purchases entry',
  'bridges.': 'what is connected: the messengers entry',
  'broadcast.': 'the lists themselves, and what went out',
  'calendar.chat_pins': 'pins in chats',
  'calendar.invite_links': 'invitations that were answered',
  'calendar.mirror_state': 'what was copied last',
  'calendar.offers_put_away': 'offers that were closed',
  'call.pending_invite': 'a call that is ringing',
  'companion.': 'the conversation, notes and permissions: companion_tools',
  'contacts.': 'copies of the address book, and a closed note',
  'draft.': 'a message being written',
  'ha_todo.': 'what the list looked like last',
  'hidden.': 'single messages',
  'inbox.archive_note_closed': 'a closed note',
  'inbox.birthday.': 'a birthday the user entered',
  'inbox.design_note_closed': 'a closed note',
  'inbox.dismissed_sign_ins': 'closed notes',
  'inbox.last_': 'where the inbox was left',
  'inbox.name_merges_closed': 'closed offers',
  'inbox.nickname.': 'a name the user gave a chat',
  'inbox.nickphoto.': 'a picture the user gave a chat',
  'labels.': 'the labels themselves, and their chats',
  'mcp.requests': 'what programs asked for',
  'media.recovery_note_read': 'a closed note',
  'merge.': 'no page has it',
  'notify.connection_': 'how the connection was moved over',
  'notify.occasions_': 'greetings that were prepared',
  'notify.own_reactions': 'what was seen',
  'notify.permission_asked': 'whether the system asked',
  'notify.push_key': 'a key: the push entry',
  'notify.reply_reminder_': 'reminders that were given',
  'notify.reply_reminders_queued': 'reminders that wait',
  'now.mark.': 'what was put away on the page Now',
  'onboarding.': 'the first start',
  'privacy.usage_stats_asked': 'whether it was asked',
  'profile.picture.previews': 'small copies of the picture',
  'push.up_': 'where push arrives: the push entry',
  'reactions.': 'picked while reacting',
  'recovery_key.': 'the recovery_key entry',
  'reminders.cleared_seen': 'what was seen',
  'reminders.links': 'which entry belongs to which',
  'requests.accepted': 'single chats',
  'review.': 'when the store was asked for a rating',
  'rooms.': 'what was seen',
  'saved.': 'single messages',
  'schedule.': 'the scheduled messages themselves',
  'secrets.': 'the state of the keychain',
  'send.queue': 'messages that wait',
  'snooze.': 'single chats',
  'status.hidden_senders': 'single people',
  'status.rings': 'what was seen',
  'status.seen': 'what was seen',
  'stickers.recent': 'used last',
  'sync.device': 'the id of this device',
  'sync.offer_closed': 'a closed note',
  'tip_signs.': 'what speaks for a tip',
  'tips.star': 'when the star was offered',
  'tips.tip.': 'when a tip was shown',
  'todo.ai_enabled': 'the old key of the to-do assistant',
  'todo.ha_link.': 'which entry belongs to which',
  'todo.item': 'the to-dos themselves',
  'todo.log.': 'what was done',
  'todo.points_changed': 'when it changed',
  'todo.reminders_cleared': 'what was cleared',
  'todo.share_changed': 'when it changed',
  'todo.stats_reset': 'when it was reset',
  'todo_score.': 'what was seen of others',
  'update.last_check_ms': 'when it looked last',
  'update.notified_version': 'what was told last',
  'whats_new.': 'what was shown',
};

/// Constants that look the same and are stored nowhere: ids of channels,
/// events, commands and addresses.
final _notAKey = RegExp(
  r'^(app\.sennit|chat\.sennit|com\.|de\.|fi\.|group\.|im\.|m\.|matrix\.|'
  r'org\.|sennit\.|weft\.)|^(attachment\.bytes|block\.target|media\.fetch|'
  r'note\.(leave|find)$|flutter_secure_storage\.dat|'
  r'now\.save|timeline\.|broadcast\.save|ai\.draft|ai\.suggest)',
);

Set<String> _storedKeys() {
  final keys = <String>{};
  final constant = RegExp(
    r"const (?:String )?\w+\s*=\s*'([a-z_]+\.[a-z_.0-9]*)'",
  );
  final roots = [
    Directory('lib'),
    for (final package in Directory('../../packages').listSync())
      Directory('${package.path}/lib'),
  ];
  for (final root in roots.where((r) => r.existsSync())) {
    for (final file in root.listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      if (file.path.contains('/l10n/') || file.path.contains('/ai_settings/')) {
        continue;
      }
      for (final match in constant.allMatches(file.readAsStringSync())) {
        if (!_notAKey.hasMatch(match[1]!)) keys.add(match[1]!);
      }
    }
  }
  return keys;
}

/// The fields a class writes with `toJson`, from its source.
Set<String> _fields(String path, String type) {
  final source = File(path).readAsStringSync();
  final from = source.indexOf(RegExp('class $type\\b'));
  final json = source.indexOf('toJson() =>', from);
  final body = source.substring(json, source.indexOf('};', json));
  return {
    for (final match in RegExp(r"'([a-zA-Z_]+)':").allMatches(body)) match[1]!,
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initializeDateFormatting);

  final claimed = {for (final spec in settingCatalogue) ...spec.keys};
  final claimedKeys = {for (final key in claimed) key.split('#').first};

  group('nothing is left out', () {
    final keys = _storedKeys();

    test('every stored setting has an entry, or a reason to have none', () {
      expect(keys.length, greaterThan(200));
      expect(
        {
          for (final key in keys)
            if (!claimedKeys.contains(key) &&
                !_notASetting.keys.any(key.startsWith))
              key,
        },
        isEmpty,
        reason:
            'a new setting needs an entry in setting_catalogue.dart, with '
            'what an AI may do with it',
      );
    });

    test('no reason hides an entry or is left over', () {
      for (final prefix in _notASetting.keys) {
        expect(
          keys.where((k) => k.startsWith(prefix)),
          isNotEmpty,
          reason: prefix,
        );
      }
    });

    test('every entry is about a key that exists', () {
      final read = {
        for (final feature in AiFeatureSwitch.values) feature.setting,
        // Read where they are written, without a constant.
        'search.embedding_dimensions',
      };
      expect(claimedKeys.difference(keys).difference(read), isEmpty);
    });

    for (final (path, type, key, inside, skip) in [
      (
        '../../packages/weft_notify/lib/src/rules.dart',
        'NotificationPolicy',
        WeftSettings.notifyPolicy,
        '',
        {'quietHours', 'chats'},
      ),
      (
        '../../packages/weft_notify/lib/src/rules.dart',
        'QuietHours',
        WeftSettings.notifyPolicy,
        'quietHours.',
        <String>{},
      ),
      (
        '../../packages/weft_notify/lib/src/rules.dart',
        'ChatNotificationOverride',
        WeftSettings.notifyPolicy,
        'chats.',
        <String>{},
      ),
      (
        '../../packages/weft_notify/lib/src/reply_reminders.dart',
        'ReplyReminderSettings',
        WeftSettings.notifyReplyReminders,
        '',
        <String>{},
      ),
      (
        'lib/services/occasions/occasions.dart',
        'OccasionSettings',
        'notify.occasions',
        '',
        <String>{},
      ),
      (
        'lib/services/companion/companion.dart',
        'CompanionSettings',
        'companion.settings',
        '',
        <String>{},
      ),
    ]) {
      test('every field of $type has an entry', () {
        final fields = _fields(path, type).difference(skip);
        expect(fields, isNotEmpty);
        expect({
          for (final field in fields)
            if (!claimed.contains('$key#$inside$field')) field,
        }, isEmpty);
      });
    }

    testWidgets('every row the settings search knows has an entry', (
      tester,
    ) async {
      late List<SettingsSearchEntry> rows;
      final l10n = lookupAppL10n(const Locale('en'));
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              rows = nestedSettingsEntries(
                l10n,
                android: true,
                showSms: true,
                showSennitWeb: true,
                showSennitAi: true,
                showRaiseToListen: true,
                push: (_, _) {},
                locked: (_) => false,
                openPro: (_) {},
                context: context,
                features: const <SettingsEntry>[],
              );
              return const SizedBox();
            },
          ),
        ),
      );
      final names = {
        for (final spec in settingCatalogue) ...[
          spec.name(l10n),
          ?spec.about?.call(l10n),
        ],
      };
      final known = {
        for (final spec in settingCatalogue) spec.name(l10n).toLowerCase(),
      };
      final left = [
        for (final row in rows)
          if (!known.contains(row.title.toLowerCase()) &&
              !names.contains(row.subtitle) &&
              !_rowsWithout.containsKey(row.title))
            '${row.trail.join(' > ')}: ${row.title}',
      ];
      expect(left.join('\n'), isEmpty);
      for (final id in _rowsWithout.values.nonNulls) {
        expect(settingById(id), isNotNull, reason: id);
      }
    });
  });

  group('the levels', () {
    test('ids are there once', () {
      final ids = [for (final spec in settingCatalogue) spec.id];
      expect(ids.toSet().length, ids.length);
      for (final id in ids) {
        expect(id, matches(RegExp(r'^[a-z_]+$')));
        expect(settingById(id)!.id, id);
      }
      expect(settingById('something_new'), isNull);
    });

    test('nothing can write what only the user may', () {
      for (final spec in settingCatalogue) {
        if (spec.risk != SettingRisk.never) continue;
        expect(spec.control, isNull, reason: spec.id);
        expect(spec.changeable, isFalse, reason: spec.id);
      }
    });

    // Moving one is a decision, and shows here.
    test('what only the user may', () {
      expect(
        {
          for (final spec in settingCatalogue)
            if (spec.risk == SettingRisk.never) spec.id,
        },
        {
          'space_for_media', 'push', 'ai_prompts', //
          'memory_from_encrypted_chats', 'companion_memory', 'app_lock',
          'screen_shield', 'recovery_key', 'encryption', 'backup', 'devices',
          'sync_between_devices', 'messengers', 'integrations', 'ai_server',
          'companion_tools', 'mcp_server', 'sennit_web', 'sms', 'purchases',
          'profile_picture', 'disappearing_messages', 'delete_account',
        },
      );
    });

    test('what waits for the tap', () {
      final confirm = {
        for (final spec in settingCatalogue)
          if (spec.risk == SettingRisk.confirm && spec.changeable) spec.id,
      };
      expect(confirm, {
        'photo_quality',
        'media_auto_download',
        'media_prefetch',
        'notifications',
        'text_on_lock_screen',
        'reply_reminders',
        'greetings_prepared',
        'todo_points',
        'todo_share_points',
        'read_receipts',
        'online_status',
        'address_book_names',
        'usage_statistics',
        'link_previews',
        'link_previews_encrypted',
        'home_screen_widgets',
        'watch',
        'widget_message_text',
        'widget_names',
        'transcribe_automatically',
        'companion_writes_first',
        'ai_reply_suggestions',
        'ai_reply_draft',
        'ai_quick_messages',
        'ai_greetings',
        'ai_companion',
        'ai_auto_reply',
        'ai_translation',
        'ai_reply_check',
        'ai_good_to_know',
        'ai_calendar_events',
        'ai_todo',
        'ai_todo_difficulty',
        'ai_image_descriptions',
        'ai_person_memory',
        'ai_memory_learning',
        'ai_note_summaries',
        'ai_transcription',
        'ai_smart_search',
        'ai_source',
        'ai_read_pictures',
      });
      // Every AI feature: they decide what a model reads.
      expect(
        settingCatalogue.where(
          (s) => s.id.startsWith('ai_') && s.risk == SettingRisk.harmless,
        ),
        // The place of the AI chat in the list.
        everyElement(
          isA<SettingSpec>().having((s) => s.id, 'id', startsWith('ai_chat_')),
        ),
      );
    });

    test('what is changed at once', () {
      expect(
        {
          for (final spec in settingCatalogue)
            if (spec.risk == SettingRisk.harmless && spec.changeable) spec.id,
        },
        {
          'theme', 'design', 'accent_color', 'text_size', //
          'message_text_size', 'density', 'autoplay_gifs', 'emoji_bubble',
          'hide_deleted_messages', 'network_rail_several', 'chat_list_title',
          'keep_archived', 'ai_chat_in_list', 'ai_chat_on_top', 'statuses',
          'enter_sends',
          'keyboard_return_sends',
          'raise_to_listen',
          'only_mentions',
          'mentions_pass_mute', 'reaction_notifications', 'reaction_sound',
          'quiet_hours', 'quiet_hours_mentions', 'quiet_hours_silent',
          'chat_muted', 'chat_without_sound', 'chat_only_mentions',
          'chat_passes_quiet_hours',
          'reply_reminder_minutes',
          'reply_reminders_groups',
          'reply_reminders_muted', 'reply_reminders_quiet_hours',
          'reply_reminders_reactions', 'greetings_time',
          'todo_weekly_goal', 'detect_appointments',
          'companion_personality',
          'companion_quiet_hours',
          'update_notices',
          'tips',
          'show_advanced',
        },
      );
    });
  });

  group('over the real app', () {
    late ToolsWorld world;
    late Ref ref;

    setUp(() async {
      world = ToolsWorld(tools: const CompanionToolSettings());
      ref = world.container.read(_refProvider);
      await world.ready();
    });

    /// Another value than [value].
    Object other(SettingControl control, Object value) => switch (control) {
      ToggleControl() => value != true,
      ChoiceControl(:final options) =>
        options
            .firstWhere(
              (o) => !o.hidden && o.id != value && (o.ready?.call(ref) ?? true),
              orElse: () => options.first,
            )
            .id,
      NumberControl(:final min, :final max) => value == max ? min : max,
      HoursControl() => value is List ? false : [60, 120],
      TimeControl() => value == 600 ? 700 : 600,
      MuteControl() => value != true,
    };

    test('each one is read, written and put back', () async {
      // Two are about hours that have to be there.
      ref
          .read(notificationPolicyProvider.notifier)
          .update(
            ref
                .read(notificationPolicyProvider)
                .copyWith(
                  quietHours: const QuietHours(startMinute: 60, endMinute: 90),
                ),
          );
      // The system's switch for the address book, and one source only.
      // An open mute is the server's.
      const needsMore = {
        'address_book_names',
        'ai_source',
        'chat_muted',
        'update_notices',
      };
      for (final spec in settingCatalogue) {
        final control = spec.control;
        if (control == null || needsMore.contains(spec.id)) continue;
        final chat = spec.perChat ? '!anna' : null;
        final before = control.get(ref, chat);
        expect(before, isNotNull, reason: spec.id);
        final after = other(control, before!);
        expect(jsonDecode(jsonEncode(after)), isNotNull, reason: spec.id);
        expect(await control.set(ref, after, chat), isTrue, reason: spec.id);
        await pumpEventQueue();
        expect(
          SettingControl.same(control.get(ref, chat), after),
          isTrue,
          reason: '${spec.id}: ${control.get(ref, chat)} is not $after',
        );
        expect(await control.set(ref, before, chat), isTrue, reason: spec.id);
        await pumpEventQueue();
        expect(
          SettingControl.same(control.get(ref, chat), before),
          isTrue,
          reason: '${spec.id} was not put back',
        );
      }
    });

    test('each shows its values, and takes back what it shows', () {
      for (final spec in settingCatalogue) {
        final control = spec.control;
        for (final l10n in settingLanguages) {
          expect(spec.name(l10n).trim(), isNotEmpty, reason: spec.id);
        }
        if (control is! ChoiceControl) continue;
        for (final option in control.options.where((o) => !o.hidden)) {
          expect(
            control.parse('${option.id}', current: null).value,
            option.id,
            reason: spec.id,
          );
          for (final l10n in settingLanguages) {
            expect(
              control.parse(control.show(l10n, option.id), current: null).value,
              option.id,
              reason: '${spec.id}: ${control.show(l10n, option.id)}',
            );
          }
        }
      }
    });

    test('no secret, address or token is among what the tools tell', () async {
      const secret = 'zq9xsecret';
      fakeKeychain()['llm_api_key'] = secret;
      world.stores.settings
        ..setString(
          WeftSettings.llmBaseUrl,
          'https://me:$secret@llm.example.org/v1',
        )
        ..setString(WeftSettings.embeddingBaseUrl, 'https://$secret.example')
        ..setString(WeftSettings.transcriptionBaseUrl, 'https://$secret.test')
        ..setString(WeftSettings.homeAssistantUrl, 'https://$secret.home')
        ..setString(WeftSettings.paperlessUrl, 'https://$secret.paper')
        ..setString(WeftSettings.notifyPushGateway, 'https://$secret.push')
        ..setString('web.relay_url', 'https://$secret.relay')
        ..setString(WeftSettings.inboxTitleText, 'mine')
        ..setJson(kCompanionToolsKey, {
          'servers': [
            {'id': 'a', 'name': secret, 'host': '$secret.example'},
          ],
        });
      final tools = SettingTools(ref, chats: () => const []);
      final caller = McpApiKey.inProcess(
        id: 'x',
        scopes: McpScope.values.toSet(),
      );
      final told = StringBuffer((await tools.find(caller, const {})).toJson());
      for (final spec in settingCatalogue) {
        final found = await tools.find(caller, {'query': spec.id});
        told.write(jsonEncode(found.toJson()));
        final listed = (found.toJson()['settings'] as List?) ?? const [];
        for (final entry in listed.cast<Map>()) {
          final of = settingById(entry['id'] as String)!;
          if (of.risk != SettingRisk.never && of.control != null) continue;
          // Not even whether it is on.
          expect(entry.keys, isNot(contains('value')), reason: of.id);
        }
      }
      expect('$told', isNot(contains(secret)));
      expect('$told', isNot(contains('://')));
    });

    test('a setting that is not known is not changed', () {
      expect(
        () => ref
            .read(settingChangesProvider.notifier)
            .change(settingById('read_receipts')!, false),
        throwsStateError,
      );
    });
  });
}

final _refProvider = Provider<Ref>((ref) => ref);

/// Rows of the search under another name than the entry they belong to; null
/// for one that is a heading, a way in or an action.
const _rowsWithout = <String, String?>{
  'Background push': 'push',
  'Theme': 'theme',
  'Accent colour': 'accent_color',
  'Spacing': 'density',
  'Main screen': null,
  'Space on this device': 'space_for_media',
  'Clear local media': null,
  'Lock Sennit': 'app_lock',
  'Unlock with biometrics': 'app_lock',
  'Lock after': 'app_lock',
  'Replace the recovery key': 'recovery_key',
  'Show in phone calendar': 'phone_calendar',
  'Check it works': null,
  'Reply reminders': 'reply_reminders',
  'Stay connected in the background': 'push',
  'Allow unrestricted battery use': null,
  'What the role does': 'sms',
  'RCS': 'sms',
  'Sennit AI': 'ai_source',
  'On this device': 'ai_source',
  'My own server': 'ai_source',
  'AI features': null,
  'Privacy': null,
  'Changed by AI': null,
  'Replies and writing': 'ai_sources_apart',
  'Thinking model': 'ai_server',
  'Context and answer length': 'ai_server',
  'Semantic search embeddings': 'ai_server',
  'Voice transcription': 'ai_server',
  'Local models': 'ai_sources_apart',
  'Use for AI features': 'ai_sources_apart',
  'Use for search': 'ai_sources_apart',
  'Use for voice messages': 'ai_sources_apart',
  'Learn automatically': 'ai_memory_learning',
  'Where your text goes': null,
  'Encrypted chats': null,
  'Cached previews': null,
  'Sync this device': 'sync_between_devices',
  'Include API keys and person notes': 'sync_between_devices',
  'Restore from your backup': 'encryption',
  'Create a backup': 'backup',
  'Include photos and files': 'backup',
  'Restore from a backup': 'backup',
  'Calendars to use': 'phone_calendar',
  'New events go to': 'phone_calendar',
  'Shared calendars': 'integrations',
  'Home Assistant': 'integrations',
  'paperless-ngx': 'integrations',
  'Serve on this network': 'sennit_web',
  'Reach from anywhere': 'sennit_web',
  'Run the MCP server': 'mcp_server',
  'Cloudflare tunnel': 'mcp_server',
  'API keys': 'mcp_server',
};
