import 'dart:async';
import 'dart:ui' show Color;

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_attachments/weft_attachments.dart' show MediaQuality;
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_search/weft_search.dart'
    show OpenAiCompatibleEmbeddingProvider;
import 'package:weft_store/weft_store.dart';

import '../../services/analytics/usage_consent.dart';
import '../../services/audio/voice_earpiece.dart'
    show raiseToListenSupportedProvider;
import '../../services/companion/companion.dart';
import '../../services/companion/companion_tools.dart' show kCompanionToolsKey;
import '../../services/contacts/device_contacts.dart';
import '../../services/links/link_preview_service.dart';
import '../../services/notifications/chat_sound_settings.dart'
    show canChooseChatSound;
import '../../services/snapshot/snapshot_writer.dart';
import '../../services/todo/todo_stats.dart';
import '../advanced_settings.dart' show showAdvancedProvider;
import '../ai_feature_words.dart';
import '../ai_features.dart';
import '../ai_sources.dart';
import '../billing_providers.dart';
import '../chat_mute.dart';
import '../companion_providers.dart';
import '../design_words.dart';
import '../image_reader_providers.dart';
import '../inbox_shortcuts.dart';
import '../l10n_labels.dart';
import '../llm_settings.dart';
import '../localisation.dart';
import '../notification_providers.dart';
import '../occasion_providers.dart';
import '../providers.dart';
import '../reply_reminder_providers.dart';
import '../search_providers.dart' show embeddingProviderProvider;
import '../session_providers.dart' show kDemoMode, kNoMatrix;
import '../settings.dart';
import '../snapshot_providers.dart';
import '../stores.dart';
import '../text_size.dart';
import '../tip_providers.dart' show tipsSupportedProvider;
import '../todo_gamification_providers.dart';
import '../todo_providers.dart';
import '../../services/todo/todo_order.dart';
import '../update_providers.dart';
import 'setting_control.dart';
import 'setting_spec.dart';

// ---- how settings are read and written ----------------------------------------

bool _store(Ref ref, void Function(SettingsStore settings) write) {
  final settings = storesOrNull(ref)?.settings;
  if (settings == null) return false;
  write(settings);
  ref.read(settingsRevisionProvider.notifier).bump();
  return true;
}

ToggleControl _flag(
  String key, {
  bool fallback = false,
  bool inverted = false,
  void Function(Ref ref, bool on)? then,
}) => ToggleControl(
  (ref, _) {
    final on = storesOrNull(ref)?.settings.getBool(key, fallback: fallback);
    return on == null ? null : on != inverted;
  },
  (ref, value, _) {
    final done = _store(
      ref,
      (s) => s.setBool(key, value: (value == true) != inverted),
    );
    if (done) then?.call(ref, value == true);
    return done;
  },
);

ChoiceControl _pick(
  String key, {
  required String fallback,
  required List<SettingOption> options,
}) => ChoiceControl(
  (ref, _) {
    final settings = storesOrNull(ref)?.settings;
    if (settings == null) return null;
    final id = settings.getString(key);
    return options.any((o) => o.id == id) ? id : fallback;
  },
  (ref, value, _) => _store(ref, (s) => s.setString(key, '$value')),
  options: options,
);

NumberControl _textSize(String key) => NumberControl(
  (ref, _) {
    final settings = storesOrNull(ref)?.settings;
    if (settings == null) return null;
    final scale = settings.getDouble(key) ?? 1;
    return (scale.clamp(kTextScaleMin, kTextScaleMax) * 100).round();
  },
  (ref, value, _) => _store(ref, (s) => s.setDouble(key, (value as num) / 100)),
  min: (kTextScaleMin * 100).round(),
  max: (kTextScaleMax * 100).round(),
  step: ((kTextScaleMax - kTextScaleMin) * 100 / kTextScaleDivisions).round(),
  normal: 100,
  percent: true,
);

ToggleControl _policy(
  bool Function(NotificationPolicy policy) get,
  NotificationPolicy Function(NotificationPolicy policy, bool on) set,
) => ToggleControl((ref, _) => get(ref.read(notificationPolicyProvider)), (
  ref,
  value,
  _,
) {
  final policy = ref.read(notificationPolicyProvider.notifier);
  policy.update(set(ref.read(notificationPolicyProvider), value == true));
  return true;
});

/// Null while there are no quiet hours it could be about.
ToggleControl _quiet(
  bool Function(QuietHours hours) get,
  QuietHours Function(QuietHours hours, bool on) set,
) => ToggleControl(
  (ref, _) => switch (ref.read(notificationPolicyProvider).quietHours) {
    final hours? => get(hours),
    null => null,
  },
  (ref, value, _) {
    final policy = ref.read(notificationPolicyProvider);
    final hours = policy.quietHours;
    if (hours == null) return false;
    ref
        .read(notificationPolicyProvider.notifier)
        .update(policy.copyWith(quietHours: set(hours, value == true)));
    return true;
  },
);

ToggleControl _reminder(
  bool Function(ReplyReminderSettings settings) get,
  ReplyReminderSettings Function(ReplyReminderSettings settings, bool on) set,
) => ToggleControl((ref, _) => get(ref.read(replyReminderSettingsProvider)), (
  ref,
  value,
  _,
) {
  ref
      .read(replyReminderSettingsProvider.notifier)
      .edit((s) => set(s, value == true));
  return true;
});

ToggleControl _snapshot(
  bool Function(SnapshotSettings settings) get,
  SnapshotSettings Function(SnapshotSettings settings, bool on) set,
) => ToggleControl(
  (ref, _) => switch (storesOrNull(ref)?.settings) {
    final settings? => get(SnapshotSettings.fromStore(settings)),
    null => null,
  },
  (ref, value, _) {
    final settings = storesOrNull(ref)?.settings;
    if (settings == null) return false;
    final next = set(SnapshotSettings.fromStore(settings), value == true);
    next.writeTo(settings);
    ref.read(settingsRevisionProvider.notifier).bump();
    unawaited(
      Future<void>.sync(
        () => ref.read(snapshotWriterProvider).applySettings(next),
      ),
    );
    return true;
  },
);

/// What was fetched about links goes with the switch that allowed it.
void _forgetPreviews(Ref ref, bool on) {
  if (on) return;
  storesOrNull(ref)?.linkPreviews.clear();
  ref.read(linkPreviewMemoryProvider).clear();
}

void _noteShareChange(Ref ref, bool on) => _store(
  ref,
  (s) => s.setString(
    TodoGamificationSettings.shareChanged,
    ref.read(clockProvider)().toUtc().toIso8601String(),
  ),
);

ToggleControl _companionRow(String key) => _flag(key, inverted: true);

ToggleControl _feature(AiFeatureSwitch feature) => ToggleControl(
  (ref, _) => switch (storesOrNull(ref)?.settings) {
    final settings? => aiFeatureOn(
      settings,
      feature,
      ref.read(aiAbilitiesProvider),
    ),
    null => null,
  },
  (ref, value, _) {
    final on = value == true;
    if (feature == AiFeatureSwitch.replyCheck) {
      ref
          .read(replyReminderSettingsProvider.notifier)
          .edit((s) => s.copyWith(askAi: on));
      return true;
    }
    final done = _store(ref, (s) => feature.write(s, on: on));
    if (done && feature == AiFeatureSwitch.companion) {
      unawaited(ref.read(companionServiceProvider).switched());
    }
    return done;
  },
);

SettingSet _companionSet(
  CompanionSettings Function(CompanionSettings now, Object value) change,
) => (ref, value, _) {
  final service = ref.read(companionServiceProvider);
  unawaited(service.updateSettings(change(service.settings, value)));
  return true;
};

CompanionSettings _companion(Ref ref) =>
    ref.read(companionServiceProvider).settings;

Chat? _chat(Ref ref, String? id) {
  for (final chat in ref.read(chatsProvider).value ?? const <Chat>[]) {
    if (chat.id == id) return chat;
  }
  return null;
}

ToggleControl _chatOverride(
  bool Function(ChatNotificationOverride chat, NotificationPolicy policy) get,
  ChatNotificationOverride Function(ChatNotificationOverride chat, bool on) set,
) => ToggleControl(
  (ref, id) {
    if (id == null) return null;
    final policy = ref.read(notificationPolicyProvider);
    return get(policy.overrideFor(id), policy);
  },
  (ref, value, id) {
    if (id == null) return false;
    final policy = ref.read(notificationPolicyProvider);
    ref
        .read(notificationPolicyProvider.notifier)
        .update(
          policy.withChatOverride(
            id,
            set(policy.overrideFor(id), value == true),
          ),
        );
    return true;
  },
);

/// Whether the AI can run on [source] as things are.
bool _sourceReady(Ref ref, AiSource source) {
  final settings = storesOrNull(ref)?.settings;
  if (settings == null) return false;
  return switch (source) {
    AiSource.sennitAi =>
      ref.read(sennitAiEnabledProvider) &&
          (ref.read(proControllerProvider).subscribed() ||
              sennitAiFreeOn(settings)),
    AiSource.onDevice => onDeviceLlmModelOf(settings) != null,
    AiSource.server =>
      (settings.getString(WeftSettings.llmBaseUrl) ?? '').trim().isNotEmpty,
    AiSource.off => false,
  };
}

String _accentName(AppL10n l10n, String name) => switch (name) {
  'Violet' => l10n.aiSettingAccentViolet,
  'Ember' => l10n.aiSettingAccentEmber,
  'Teal' => l10n.aiSettingAccentTeal,
  'Rose' => l10n.aiSettingAccentRose,
  'Slate' => l10n.aiSettingAccentSlate,
  'Amber' => l10n.aiSettingAccentAmber,
  _ => name,
};

const Map<String, String> _accentWords = {
  'Violet': 'purple|lila|violett|morado|violeta|roxo|बैंगनी|紫色|بنفسجي',
  'Ember': 'dark orange|glut|brasa|braise',
  'Teal': 'green|turquoise|grün|türkis|verde|turquesa|vert|हरा|绿色|أخضر',
  'Rose': 'pink|rosa|rose|गुलाबी|粉色|وردي',
  'Slate': 'blue|blau|azul|bleu|नीला|蓝色|أزرق',
  'Amber':
      'orange|yellow|bernstein|gelb|naranja|amarillo|laranja|amarelo|'
      'jaune|नारंगी|橙色|برتقالي',
};

// ---- what else is stored ---------------------------------------------------------

/// Whether quiet hours from [start] to [end] are more than half the day.
bool _isLong(Object? start, Object? end) =>
    ((end as num) - (start as num)) % (24 * 60) > 12 * 60;

/// Whether the quiet hours, as they are set, are more than half the day.
bool _quietIsLong(Ref ref) =>
    switch (ref.read(notificationPolicyProvider).quietHours) {
      final hours? => _isLong(hours.startMinute, hours.endMinute),
      null => false,
    };

/// Whether the AI reads the messages that reply reminders are about.
bool _aiChecksReplies(Ref ref) {
  final settings = ref.read(replyReminderSettingsProvider);
  return settings.enabled && settings.askAi;
}

/// What a model reads to find appointments: pictures, when one sees them,
/// and messages with a date, when search runs on a server.
String? _bringsAppointments(Ref ref, AppL10n l10n) {
  final reads = [
    if (ref.read(imageReaderProvider).usesModel)
      l10n.aiSettingBringsPictures(l10n.aiReadImagesTitle),
    if (ref.read(embeddingProviderProvider)
        is OpenAiCompatibleEmbeddingProvider)
      l10n.aiSettingBringsDates(l10n.aiFeatureSearchTitle),
  ];
  return reads.isEmpty ? null : reads.join(' ');
}

/// Whether greetings go out by themselves once they are prepared.
bool _sendsGreetings(Ref ref) {
  final settings = ref.read(occasionSettingsProvider);
  return settings.autoSend || settings.autoSendChats.isNotEmpty;
}

bool _updatePolicy(
  Ref ref,
  NotificationPolicy Function(NotificationPolicy policy) change,
) {
  ref
      .read(notificationPolicyProvider.notifier)
      .update(change(ref.read(notificationPolicyProvider)));
  return true;
}

/// The hours with what is let through in them.
final _quietHoursKept = SettingKeep(
  (ref, _) => {
    'hours': ref.read(notificationPolicyProvider).quietHours?.toJson(),
  },
  (ref, kept, _) => _updatePolicy(ref, (policy) {
    final before = QuietHours.fromJson(kept['hours']);
    final now = policy.quietHours;
    return policy.copyWith(
      quietHours: before == null
          ? null
          : (now ?? before).copyWith(
              startMinute: before.startMinute,
              endMinute: before.endMinute,
              offsetMinutes: clock.now().timeZoneOffset.inMinutes,
            ),
    );
  }),
);

final _reactionsKept = SettingKeep(
  (ref, _) {
    final policy = ref.read(notificationPolicyProvider);
    return {
      'direct': policy.reactionsInDirectChats,
      'groups': policy.reactionsInGroups,
    };
  },
  (ref, kept, _) => _updatePolicy(
    ref,
    (policy) => policy.copyWith(
      reactionsInDirectChats: kept['direct'] == true,
      reactionsInGroups: kept['groups'] == true,
    ),
  ),
);

/// The yes there was, which is not always one to the question asked now.
final _usageKept = SettingKeep(
  (ref, _) {
    final settings = storesOrNull(ref)?.settings;
    return {
      'consent': settings == null
          ? UsageConsent.none.name
          : UsageConsent.of(settings).name,
    };
  },
  (ref, kept, _) => _store(ref, (s) {
    if (kept['consent'] == UsageConsent.earlier.name) {
      s
        ..remove(WeftSettings.usageAllowed)
        ..setBool(WeftSettings.usageStats, value: true);
    } else {
      answerUsageStats(
        s,
        allowed: kept['consent'] == UsageConsent.current.name,
      );
    }
  }),
);

/// Of one chat, where nothing chosen means: like the whole app.
final _chatMentionsKept = SettingKeep(
  (ref, id) => {
    'own': id == null
        ? null
        : ref.read(notificationPolicyProvider).overrideFor(id).mentionsOnly,
  },
  (ref, kept, id) =>
      id != null &&
      _updatePolicy(
        ref,
        (policy) => policy.withChatOverride(
          id,
          policy
              .overrideFor(id)
              .copyWith(
                mentionsOnly: switch (kept['own']) {
                  final bool own => own,
                  _ => null,
                },
              ),
        ),
      ),
);

/// A mute here, with its end, and the one on the server.
final _muteKept = SettingKeep(
  (ref, id) {
    if (id == null) return const {};
    final own = ref.read(notificationPolicyProvider).overrideFor(id);
    return {
      'muted': own.muted,
      'until': own.mutedUntil?.millisecondsSinceEpoch,
      'server': _chat(ref, id)?.muted ?? false,
    };
  },
  (ref, kept, id) async {
    if (id == null) return false;
    final server = _chat(ref, id)?.muted ?? false;
    if (kept['server'] == true && !server) {
      await ref.read(chatRepositoryProvider).setMuted(id, muted: true);
    } else if (kept['server'] != true && server) {
      if (!await ref.read(chatMuterProvider).unmute(id, onServer: true)) {
        return false;
      }
    }
    return _putOwnMute(ref, id, kept);
  },
);

bool _putOwnMute(Ref ref, String id, Map<String, Object?> kept) =>
    _updatePolicy(
      ref,
      (policy) => policy.withChatOverride(
        id,
        policy
            .overrideFor(id)
            .copyWith(
              muted: kept['muted'] == true,
              mutedUntil: switch (kept['until']) {
                final int until => DateTime.fromMillisecondsSinceEpoch(
                  until,
                  isUtc: true,
                ),
                _ => null,
              },
            ),
      ),
    );

/// Both ends: the same minute twice is none, whichever it is.
final _companionQuietKept = SettingKeep(
  (ref, _) {
    final settings = _companion(ref);
    return {'start': settings.quietStart, 'end': settings.quietEnd};
  },
  (ref, kept, _) => _companionSet(
    (now, _) => now.copyWith(
      quietStart: (kept['start'] as num?)?.toInt(),
      quietEnd: (kept['end'] as num?)?.toInt(),
    ),
  )(ref, false, null),
);

// ---- the catalogue ---------------------------------------------------------------

/// Every setting of Sennit, for the tools of the companion and of the MCP
/// server: the only place that says what an AI or a program may do with it.
///
/// A setting that is not here cannot be changed by either, and a test fails
/// until it is: `test/ai_settings_catalogue_test.dart`.
final List<SettingSpec> settingCatalogue = [
  ..._look,
  ..._list,
  ..._writing,
  ..._media,
  ..._notifications,
  ..._chats,
  ..._reminders,
  ..._todos,
  ..._privacy,
  ..._ai,
  ..._companionOwn,
  ..._elsewhere,
  ..._onlyTheUser,
];

/// The setting called [id].
SettingSpec? settingById(String id) => _byId[id];
final Map<String, SettingSpec> _byId = {
  for (final spec in settingCatalogue) spec.id: spec,
};

final List<SettingSpec> _look = [
  SettingSpec(
    'theme',
    risk: SettingRisk.harmless,
    page: SettingPage.appearance,
    name: (l) => l.aiSettingTheme,
    keys: const [WeftSettings.themeMode],
    words:
        'dark mode|light mode|night mode|darkmode|dark theme|light theme|'
        'dunkelmodus|dunkler modus|hellmodus|heller modus|nachtmodus|dunkel|'
        'hell|modo oscuro|modo claro|modo noche|mode sombre|mode clair|'
        'modo escuro|modo noturno|डार्क मोड|लाइट मोड|深色模式|浅色模式|夜间模式|'
        'الوضع الداكن|الوضع الفاتح|الوضع الليلي|الوضع المظلم',
    control: ChoiceControl(
      (ref, _) => ref.read(appearanceProvider).mode.name,
      (ref, value, _) {
        ref
            .read(appearanceProvider.notifier)
            .setMode(WeftThemeMode.values.byName('$value'));
        return true;
      },
      options: [
        SettingOption(
          'system',
          (l) => l.aiSettingThemeSystem,
          words: 'auto|automatic|automatisch|automático|automatique|automatico',
        ),
        SettingOption(
          'light',
          (l) => l.aiSettingThemeLight,
          words: 'light mode|hellmodus|bright|hell|helles|modo claro',
        ),
        SettingOption(
          'dark',
          (l) => l.aiSettingThemeDark,
          words:
              'dark mode|night|dunkelmodus|dunkler modus|dunkel|dunkles|'
              'nachtmodus|oscuro|sombre|escuro|on|ein|an',
        ),
        SettingOption(
          'amoled',
          (l) => l.aiSettingThemeBlack,
          words: 'black|oled|schwarz|negro|noir|preto|काला|黑色|أسود',
        ),
      ],
    ),
  ),
  SettingSpec(
    'design',
    risk: SettingRisk.harmless,
    page: SettingPage.appearance,
    name: (l) => l.appearanceDesign,
    keys: const [WeftSettings.design],
    words: 'look|app look|aussehen',
    control: ChoiceControl(
      (ref, _) => ref.read(appearanceProvider).design.id,
      (ref, value, _) {
        ref.read(appearanceProvider.notifier).setDesign(designWithId('$value'));
        return true;
      },
      options: [
        for (final design in designChoices)
          SettingOption(design.id, design.name, words: design.word),
      ],
    ),
  ),
  SettingSpec(
    'accent_color',
    risk: SettingRisk.harmless,
    page: SettingPage.appearance,
    name: (l) => l.aiSettingAccent,
    keys: const [WeftSettings.seedColor],
    words:
        'accent|colour|color|farbe|akzentfarbe|color de acento|couleur|'
        'cor|रंग|颜色|主题色|اللون|لون',
    control: ChoiceControl(
      (ref, _) {
        final seed = ref.read(appearanceProvider).seed;
        for (final preset in weftAccentPresets) {
          if (preset.color == seed) return preset.name.toLowerCase();
        }
        return 'own ${seed.toARGB32()}';
      },
      (ref, value, _) {
        // Only when undoing: a color of the user's own.
        if ('$value'.split(' ') case ['own', final argb]) {
          final color = int.tryParse(argb);
          if (color == null) return false;
          ref.read(appearanceProvider.notifier).setSeed(Color(color));
          return true;
        }
        for (final preset in weftAccentPresets) {
          if (preset.name.toLowerCase() != value) continue;
          ref.read(appearanceProvider.notifier).setSeed(preset.color);
          return true;
        }
        return false;
      },
      other: (l) => l.aiSettingAccentOwn,
      options: [
        for (final preset in weftAccentPresets)
          SettingOption(
            preset.name.toLowerCase(),
            (l) => _accentName(l, preset.name),
            words: _accentWords[preset.name] ?? '',
          ),
      ],
    ),
  ),
  SettingSpec(
    'text_size',
    risk: SettingRisk.harmless,
    page: SettingPage.appearance,
    name: (l) => l.appearanceTextSize,
    keys: const [WeftSettings.textScale],
    words:
        'text|font|font size|letters|schrift|schriftgröße|textgröße|letra|'
        'tamaño de letra|texto|texte|police|taille du texte|letras|fonte|'
        'tamanho do texto|टेक्स्ट|अक्षर|文字|字体|字号|النص|الخط|حجم الخط',
    control: _textSize(WeftSettings.textScale),
  ),
  SettingSpec(
    'message_text_size',
    risk: SettingRisk.harmless,
    page: SettingPage.appearance,
    name: (l) => l.appearanceMessageTextSize,
    keys: const [WeftSettings.messageTextScale],
    words: 'message text|text of messages|nachrichtentext',
    control: _textSize(WeftSettings.messageTextScale),
  ),
  SettingSpec(
    'density',
    risk: SettingRisk.harmless,
    page: SettingPage.appearance,
    name: (l) => l.aiSettingDensity,
    keys: const [WeftSettings.density],
    words:
        'density|spacing|compact|dichte|abstände|abstand|kompakt|kompakter|'
        'enger|densidad|espaciado|compacto|densité|espacement|densidade|'
        'espaçamento|घनत्व|密度|间距|紧凑|الكثافة|التباعد',
    control: ChoiceControl(
      (ref, _) => switch (ref.read(appearanceProvider).densityScale.round()) {
        <= -2 => 'tightest',
        -1 => 'tight',
        0 => 'normal',
        1 => 'roomy',
        _ => 'roomiest',
      },
      (ref, value, _) {
        final at = const [
          'tightest',
          'tight',
          'normal',
          'roomy',
          'roomiest',
        ].indexOf('$value');
        if (at < 0) return false;
        ref.read(appearanceProvider.notifier).setDensity(at - 2);
        return true;
      },
      ordered: true,
      options: [
        SettingOption('tightest', (l) => l.aiSettingDensityTightest),
        SettingOption(
          'tight',
          (l) => l.aiSettingDensityTight,
          words: 'compact|kompakt|compacto|compacte|紧凑',
        ),
        SettingOption(
          'normal',
          (l) => l.aiSettingDensityNormal,
          words: 'default|standard|normal',
        ),
        SettingOption(
          'roomy',
          (l) => l.aiSettingDensityRoomy,
          words: 'comfortable|komfortabel|cómodo|confortable|confortável',
        ),
        SettingOption('roomiest', (l) => l.aiSettingDensityRoomiest),
      ],
    ),
  ),
  SettingSpec(
    'autoplay_gifs',
    risk: SettingRisk.harmless,
    page: SettingPage.appearance,
    name: (l) => l.appearanceAutoplayTitle,
    about: (l) => l.appearanceAutoplaySubtitle,
    keys: const [WeftSettings.mediaAutoplay],
    words: 'autoplay|gifs|gif',
    control: _flag(WeftSettings.mediaAutoplay, fallback: true),
  ),
  SettingSpec(
    'emoji_bubble',
    risk: SettingRisk.harmless,
    page: SettingPage.appearance,
    name: (l) => l.appearanceEmojiBubbleTitle,
    about: (l) => l.appearanceEmojiBubbleSubtitle,
    keys: const [WeftSettings.emojiOnlyBubble],
    words: 'emoji bubble|emoji blase',
    control: _flag(WeftSettings.emojiOnlyBubble, fallback: true),
  ),
  SettingSpec(
    'hide_deleted_messages',
    risk: SettingRisk.harmless,
    page: SettingPage.appearance,
    name: (l) => l.appearanceHideDeletedTitle,
    about: (l) => l.appearanceHideDeletedSubtitle,
    keys: const [WeftSettings.hideDeletedMessages],
    words: 'deleted messages|gelöschte nachrichten',
    control: _flag(WeftSettings.hideDeletedMessages),
  ),
  SettingSpec(
    'app_icon',
    risk: SettingRisk.harmless,
    page: SettingPage.appearance,
    name: (l) => l.appearanceAppIcon,
  ),
];

final List<SettingSpec> _list = [
  SettingSpec(
    'network_rail_several',
    risk: SettingRisk.harmless,
    page: SettingPage.appearance,
    name: (l) => l.appearanceRailMultiSelectTitle,
    about: (l) => l.appearanceRailMultiSelectSubtitle,
    keys: const [WeftSettings.railMultiSelect],
    control: _flag(WeftSettings.railMultiSelect),
  ),
  SettingSpec(
    'chat_list_title',
    risk: SettingRisk.harmless,
    page: SettingPage.mainScreen,
    name: (l) => l.mainScreenTitleHeading,
    about: (l) => l.mainScreenTitleHeadingSubtitle,
    keys: const [WeftSettings.inboxTitleMode, WeftSettings.inboxTitleText],
    words: 'header title|titel oben|main screen title',
    control: _pick(
      WeftSettings.inboxTitleMode,
      fallback: InboxTitleMode.standard.id,
      options: [
        SettingOption(
          InboxTitleMode.standard.id,
          (l) => l.mainScreenTitleStandard,
          words: 'standard|show|on',
        ),
        SettingOption(
          InboxTitleMode.hidden.id,
          (l) => l.mainScreenTitleHidden,
          words: 'none|hide|off|no title|kein titel',
        ),
        SettingOption(
          InboxTitleMode.custom.id,
          (l) => l.mainScreenTitleCustom,
          hidden: true,
        ),
      ],
    ),
  ),
  SettingSpec(
    'shortcut_icons',
    risk: SettingRisk.harmless,
    page: SettingPage.mainScreen,
    name: (l) => l.mainScreenShortcutsHeading,
    about: (l) => l.mainScreenShortcutsSubtitle,
    keys: const [WeftSettings.inboxShortcuts],
  ),
  SettingSpec(
    'home_bars',
    risk: SettingRisk.harmless,
    page: SettingPage.mainScreen,
    name: (l) => l.mainScreenBarHeading,
    about: (l) => l.mainScreenTopHeading,
    keys: const [WeftSettings.inboxBarPrefix],
    words:
        'bottom bar|tab bar|navigation bar|untere leiste|tableiste|'
        'barra inferior|barre du bas|नीचे की पट्टी|底部栏|底部导航|الشريط السفلي',
  ),
  SettingSpec(
    'keep_archived',
    risk: SettingRisk.harmless,
    page: SettingPage.chats,
    name: (l) => l.settingsKeepArchivedTitle,
    about: (l) => l.settingsKeepArchivedSubtitle,
    keys: const [WeftSettings.keepArchived],
    words: 'archive|archived chats|archiv|archivierte chats',
    control: _flag(WeftSettings.keepArchived),
    // An archived chat then stays silent for good.
    tapFor: (_, value) => value == true,
  ),
  SettingSpec(
    'networks_hidden_from_all',
    risk: SettingRisk.harmless,
    page: SettingPage.networks,
    name: (l) => l.settingsHiddenNetworksTitle,
    keys: const [WeftSettings.inboxHiddenFromAll],
  ),
  SettingSpec(
    'ai_chat_in_list',
    risk: SettingRisk.harmless,
    page: SettingPage.companion,
    name: (l) => l.companionShowInList,
    about: (l) => l.companionShowInListBody,
    keys: const [WeftSettings.inboxAiChatHidden],
    words: 'ai chat in the list|ki chat in der liste',
    control: _companionRow(WeftSettings.inboxAiChatHidden),
  ),
  SettingSpec(
    'ai_chat_on_top',
    risk: SettingRisk.harmless,
    page: SettingPage.companion,
    name: (l) => l.companionKeepOnTop,
    about: (l) => l.companionKeepOnTopBody,
    keys: const [WeftSettings.inboxAiChatNotOnTop],
    words: 'ai chat on top|ki chat oben',
    control: _companionRow(WeftSettings.inboxAiChatNotOnTop),
  ),
  SettingSpec(
    'statuses',
    risk: SettingRisk.harmless,
    page: SettingPage.chats,
    name: (l) => l.settingsStatusesTitle,
    about: (l) => l.settingsStatusesSubtitleRings,
    keys: const [WeftSettings.statusMode],
    words: 'stories|status rings|statusringe',
    control: _pick(
      WeftSettings.statusMode,
      fallback: 'rings',
      options: [
        SettingOption('rings', (l) => l.settingsStatusModeRings, words: 'on'),
        SettingOption('group', (l) => l.settingsStatusModeGroup),
        SettingOption('off', (l) => l.settingsStatusModeOff),
      ],
    ),
  ),
];

final List<SettingSpec> _writing = [
  SettingSpec(
    'enter_sends',
    risk: SettingRisk.harmless,
    page: SettingPage.chats,
    name: (l) => l.settingsSendOnEnterTitle,
    about: (l) => l.settingsSendOnEnterSubtitleOn,
    keys: const [WeftSettings.sendOnEnter],
    words: 'enter|enter key|return key|enter taste|entrée|eingabetaste|回车',
    control: _flag(WeftSettings.sendOnEnter),
  ),
  SettingSpec(
    'keyboard_return_sends',
    risk: SettingRisk.harmless,
    page: SettingPage.chats,
    name: (l) => l.settingsSendWithReturnTitle,
    about: (l) => l.settingsSendWithReturnSubtitleOn,
    keys: const [WeftSettings.sendWithReturn],
    control: _flag(WeftSettings.sendWithReturn),
  ),
  SettingSpec(
    'photo_quality',
    // The original of a photo may say where it was taken.
    risk: SettingRisk.confirm,
    page: SettingPage.chats,
    name: (l) => l.settingsMediaQualityTitle,
    keys: const [WeftSettings.mediaQuality],
    about: (l) => l.mediaQualityLocationNote,
    words:
        'photo quality|picture quality|image quality|video quality|'
        'bildqualität|videoqualität',
    control: _pick(
      WeftSettings.mediaQuality,
      // What the page shows when nothing was chosen.
      fallback: MediaQuality.fromId(null).id,
      options: [
        for (final quality in MediaQuality.values)
          SettingOption(quality.id, (l) => l.mediaQualityLabel(quality)),
      ],
    ),
  ),
];

final List<SettingSpec> _media = [
  SettingSpec(
    'media_auto_download',
    risk: SettingRisk.confirm,
    page: SettingPage.storage,
    name: (l) => l.storageAutoDownloadTitle,
    about: (l) => l.storageAutoDownloadSubtitle,
    keys: const [WeftSettings.mediaAutoDownload],
    words: 'auto download|automatic download|automatischer download',
    control: _flag(WeftSettings.mediaAutoDownload, fallback: true),
  ),
  SettingSpec(
    'media_prefetch',
    risk: SettingRisk.confirm,
    page: SettingPage.storage,
    name: (l) => l.storagePrefetchTitle,
    about: (l) => l.storagePrefetchSubtitle,
    keys: const [WeftSettings.mediaPrefetch],
    control: _pick(
      WeftSettings.mediaPrefetch,
      fallback: 'wifi',
      options: [
        SettingOption('off', (l) => l.storagePrefetchOff),
        SettingOption('wifi', (l) => l.storagePrefetchWifi, words: 'wlan'),
        SettingOption('always', (l) => l.storagePrefetchAlways, words: 'on'),
      ],
    ),
  ),
  SettingSpec(
    'raise_to_listen',
    risk: SettingRisk.harmless,
    page: SettingPage.storage,
    name: (l) => l.raiseToListenTitle,
    about: (l) => l.raiseToListenSubtitle,
    keys: const [WeftSettings.raiseToListen],
    control: _flag(WeftSettings.raiseToListen, fallback: true),
    available: (ref) => ref.read(raiseToListenSupportedProvider).value ?? false,
  ),
  SettingSpec(
    'keep_camera_photos',
    // It writes to the phone's photo library and needs its permission.
    risk: SettingRisk.confirm,
    page: SettingPage.storage,
    name: (l) => l.keepPhotosTitle,
    keys: const [WeftSettings.mediaKeepCameraPhotos],
  ),
  SettingSpec(
    'space_for_media',
    // Less space deletes what is over it.
    risk: SettingRisk.never,
    page: SettingPage.storage,
    name: (l) => l.storageLimitTitle,
    keys: const [WeftSettings.mediaLimitMb],
    words: 'storage limit|clear media|delete media|speicherplatz',
  ),
];

final List<SettingSpec> _notifications = [
  SettingSpec(
    'notifications',
    risk: SettingRisk.confirm,
    page: SettingPage.notifications,
    name: (l) => l.settingsNotificationsTitle,
    keys: const ['${WeftSettings.notifyPolicy}#enabled'],
    control: _policy((p) => p.enabled, (p, on) => p.copyWith(enabled: on)),
  ),
  SettingSpec(
    'only_mentions',
    risk: SettingRisk.harmless,
    page: SettingPage.notifications,
    name: (l) => l.notificationsMentionsOnlyTitle,
    about: (l) => l.notificationsMentionsOnlySubtitle,
    keys: const ['${WeftSettings.notifyPolicy}#mentionsOnly'],
    control: _policy(
      (p) => p.mentionsOnly,
      (p, on) => p.copyWith(mentionsOnly: on),
    ),
    // All other messages are silent, with no end.
    tapFor: (_, value) => value == true,
  ),
  SettingSpec(
    'mentions_pass_mute',
    risk: SettingRisk.harmless,
    page: SettingPage.notifications,
    name: (l) => l.notificationsMentionsBypassTitle,
    about: (l) => l.notificationsMentionsBypassSubtitle,
    keys: const ['${WeftSettings.notifyPolicy}#mentionsBypassMute'],
    control: _policy(
      (p) => p.mentionsBypassMute,
      (p, on) => p.copyWith(mentionsBypassMute: on),
    ),
    // What is muted is then silent altogether.
    tapFor: (_, value) => value == false,
  ),
  SettingSpec(
    'reaction_notifications',
    risk: SettingRisk.harmless,
    page: SettingPage.notifications,
    name: (l) => l.notificationsReactionsTitle,
    about: (l) => l.notificationsReactionsSubtitle,
    keys: const [
      '${WeftSettings.notifyPolicy}#reactionsInDirectChats',
      '${WeftSettings.notifyPolicy}#reactionsInGroups',
    ],
    words:
        'reactions|reaktionen|reacciones|réactions|reações|प्रतिक्रियाएँ|'
        '回应|表情回应|التفاعلات',
    control: ChoiceControl(
      (ref, _) => ref.read(notificationPolicyProvider).reactionMode.name,
      (ref, value, _) {
        ref
            .read(notificationPolicyProvider.notifier)
            .update(
              ref
                  .read(notificationPolicyProvider)
                  .copyWith(
                    reactionMode: ReactionNotifications.values.byName('$value'),
                  ),
            );
        return true;
      },
      options: [
        SettingOption(
          'everywhere',
          (l) => l.notificationsReactionsEverywhere,
          words: 'on|all|ein|an|alle',
        ),
        SettingOption(
          'directChats',
          (l) => l.notificationsReactionsDirectOnly,
          words: 'direct chats',
        ),
        SettingOption('off', (l) => l.notificationsModeOff),
      ],
    ),
    keep: _reactionsKept,
  ),
  SettingSpec(
    'reaction_sound',
    risk: SettingRisk.harmless,
    page: SettingPage.notifications,
    name: (l) => l.notificationsReactionsSoundTitle,
    about: (l) => l.notificationsReactionsSoundSubtitle,
    keys: const ['${WeftSettings.notifyPolicy}#reactionsMakeSound'],
    control: _policy(
      (p) => p.reactionsMakeSound,
      (p, on) => p.copyWith(reactionsMakeSound: on),
    ),
    // On Android the system's own page has it.
    available: (_) => !canChooseChatSound,
  ),
  SettingSpec(
    'notification_sound',
    risk: SettingRisk.harmless,
    page: SettingPage.notifications,
    name: (l) => l.chatSoundTitle,
    keys: const [
      '${WeftSettings.notifyPolicy}#sound',
      '${WeftSettings.notifyPolicy}#chats.sound',
    ],
  ),
  SettingSpec(
    'text_on_lock_screen',
    risk: SettingRisk.confirm,
    page: SettingPage.notifications,
    name: (l) => l.notificationsShowPreviewsTitle,
    about: (l) => l.notificationsShowPreviewsSubtitle,
    keys: const ['${WeftSettings.notifyPolicy}#showPreviews'],
    words:
        'lock screen|notification previews|notification content|sperrbildschirm|'
        'pantalla de bloqueo|écran de verrouillage|tela de bloqueio|'
        'लॉक स्क्रीन|锁屏|锁定屏幕|شاشة القفل',
    control: _policy(
      (p) => p.showPreviews,
      (p, on) => p.copyWith(showPreviews: on),
    ),
  ),
  SettingSpec(
    'quiet_hours',
    risk: SettingRisk.harmless,
    page: SettingPage.notifications,
    name: (l) => l.notificationsQuietHoursTitle,
    about: (l) => l.notificationsQuietHoursSubtitle,
    keys: const [
      '${WeftSettings.notifyPolicy}#quietHours.startMinute',
      '${WeftSettings.notifyPolicy}#quietHours.endMinute',
      '${WeftSettings.notifyPolicy}#quietHours.offsetMinutes',
    ],
    words:
        'quiet hours|do not disturb|quiet time|ruhezeit|ruhezeiten|'
        'ruhestunden|nicht stören|horas de silencio|no molestar|'
        'heures calmes|ne pas déranger|horário silencioso|'
        'horas de silêncio|não perturbe|शांत समय|शांत घंटे|免打扰|勿扰|安静时间|'
        'ساعات الهدوء|عدم الإزعاج',
    control: HoursControl(
      (ref, _) => switch (ref.read(notificationPolicyProvider).quietHours) {
        final hours? => [hours.startMinute, hours.endMinute],
        null => false,
      },
      (ref, value, _) {
        final policy = ref.read(notificationPolicyProvider);
        final QuietHours? next;
        if (value case [final num start, final num end]) {
          // The offset is how a background isolate reads the times, so it is
          // stamped on every edit, as on the settings page.
          final offset = clock.now().timeZoneOffset.inMinutes;
          next =
              (policy.quietHours ??
                      const QuietHours(startMinute: 0, endMinute: 0))
                  .copyWith(
                    startMinute: start.toInt(),
                    endMinute: end.toInt(),
                    offsetMinutes: offset,
                  );
        } else {
          next = null;
        }
        ref
            .read(notificationPolicyProvider.notifier)
            .update(policy.copyWith(quietHours: next));
        return true;
      },
      usual: const [22 * 60, 7 * 60],
    ),
    tapFor: (_, value) => value is List && _isLong(value[0], value[1]),
    keep: _quietHoursKept,
    silences: true,
  ),
  SettingSpec(
    'quiet_hours_mentions',
    risk: SettingRisk.harmless,
    page: SettingPage.notifications,
    name: (l) => l.notificationsLetMentionsThrough,
    keys: const ['${WeftSettings.notifyPolicy}#quietHours.allowMentions'],
    control: _quiet(
      (h) => h.allowMentions,
      (h, on) => h.copyWith(allowMentions: on),
    ),
    // For most of the day it is nearly all notifications.
    tapFor: (ref, value) => value == false && _quietIsLong(ref),
  ),
  SettingSpec(
    'quiet_hours_silent',
    risk: SettingRisk.harmless,
    page: SettingPage.notifications,
    name: (l) => l.notificationsDeliverSilentlyTitle,
    about: (l) => l.notificationsDeliverSilentlySubtitle,
    keys: const ['${WeftSettings.notifyPolicy}#quietHours.deliverSilently'],
    control: _quiet(
      (h) => h.deliverSilently,
      (h, on) => h.copyWith(deliverSilently: on),
    ),
    // For most of the day it is nearly all notifications.
    tapFor: (ref, value) => value == false && _quietIsLong(ref),
  ),
  SettingSpec(
    'networks_that_notify',
    risk: SettingRisk.harmless,
    page: SettingPage.notifications,
    name: (l) => l.settingsNetworksSectionTitle,
    keys: const [
      '${WeftSettings.notifyPolicy}#disabledNetworks',
      '${WeftSettings.notifyPolicy}#mutedNetworks',
    ],
  ),
  SettingSpec(
    'push',
    risk: SettingRisk.never,
    page: SettingPage.notifications,
    name: (l) => l.notificationsPushTitle,
    about: (l) => l.notificationsPushSubtitle,
    keys: const [WeftSettings.notifyPushMode, WeftSettings.notifyPushGateway],
    words: 'push gateway|background connection|stay connected',
  ),
  SettingSpec(
    'calls_in_other_apps',
    risk: SettingRisk.harmless,
    page: SettingPage.notifications,
    name: (l) => l.callAppsTitle,
    about: (l) => l.callAppsSubtitle,
  ),
];

final List<SettingSpec> _chats = [
  SettingSpec(
    'chat_muted',
    risk: SettingRisk.harmless,
    page: SettingPage.notifications,
    name: (l) => l.aiSettingChatMuted,
    about: (l) => l.notificationsMutedChatsTitle,
    keys: const [
      '${WeftSettings.notifyPolicy}#chats.muted',
      '${WeftSettings.notifyPolicy}#chats.mutedUntil',
    ],
    words:
        'mute|muted|muting|unmute|silence|stumm|stummschalten|stumm schalten|'
        'silenciar|silencia|silencie|silencio|muet|sourdine|mettre en silence|'
        'silenciado|म्यूट|静音|免打扰|اكتم|كتم|الكتم|إلغاء الكتم',
    perChat: true,
    control: MuteControl(
      (ref, id) {
        if (id == null) return null;
        final own = ref.read(notificationPolicyProvider).overrideFor(id);
        final until = own.mutedUntil;
        if (own.muted || (_chat(ref, id)?.muted ?? false)) return true;
        return until != null && own.isMutedAt(clock.now())
            ? until.millisecondsSinceEpoch
            : false;
      },
      (ref, value, id) async {
        if (id == null) return false;
        final muter = ref.read(chatMuterProvider);
        final onServer = _chat(ref, id)?.muted ?? false;
        if (value == true) {
          await muter.mute(id, duration: null);
          return true;
        }
        final before = _muteKept.read(ref, id);
        if (!await muter.unmute(id, onServer: onServer)) {
          // As it was, here too.
          _putOwnMute(ref, id, before);
          return false;
        }
        if (value is num) {
          final until = DateTime.fromMillisecondsSinceEpoch(
            value.toInt(),
            isUtc: true,
          );
          if (until.isAfter(clock.now())) {
            ref
                .read(notificationPolicyProvider.notifier)
                .muteChat(id, until: until);
          }
        }
        return true;
      },
    ),
    keep: _muteKept,
    // Without an end. How long the others may be: `SettingChanges.asks`.
    tapFor: (_, value) => value == true,
    silences: true,
  ),
  SettingSpec(
    'chat_without_sound',
    risk: SettingRisk.harmless,
    page: SettingPage.notifications,
    name: (l) => l.aiSettingChatSilent,
    about: (l) => l.chatSoundSilentSubtitle,
    keys: const ['${WeftSettings.notifyPolicy}#chats.silent'],
    words:
        'without sound|no sound|soundless|ohne ton|lautlos|sin sonido|'
        'sans son|sem som|बिना आवाज़|无声|بدون صوت',
    perChat: true,
    control: _chatOverride(
      (c, _) => c.silent,
      (c, on) => c.copyWith(silent: on),
    ),
    // With no end.
    tapFor: (_, value) => value == true,
  ),
  SettingSpec(
    'chat_only_mentions',
    risk: SettingRisk.harmless,
    page: SettingPage.notifications,
    name: (l) => l.aiSettingChatMentions,
    keys: const ['${WeftSettings.notifyPolicy}#chats.mentionsOnly'],
    words:
        'only mentions|nur erwähnungen|solo menciones|seulement les mentions',
    perChat: true,
    control: _chatOverride(
      (c, p) => c.mentionsOnly ?? p.mentionsOnly,
      (c, on) => c.copyWith(mentionsOnly: on),
    ),
    keep: _chatMentionsKept,
    // In a chat with one person that is every message, with no end.
    tapFor: (_, value) => value == true,
  ),
  SettingSpec(
    'chat_passes_quiet_hours',
    risk: SettingRisk.harmless,
    page: SettingPage.notifications,
    name: (l) => l.aiSettingChatPassesQuiet,
    keys: const ['${WeftSettings.notifyPolicy}#chats.bypassQuietHours'],
    perChat: true,
    control: _chatOverride(
      (c, _) => c.bypassQuietHours,
      (c, on) => c.copyWith(bypassQuietHours: on),
    ),
    // For most of the day it is nearly all of this chat.
    tapFor: (ref, value) => value == false && _quietIsLong(ref),
  ),
];

final List<SettingSpec> _reminders = [
  SettingSpec(
    'reply_reminders',
    risk: SettingRisk.confirm,
    page: SettingPage.replyReminders,
    name: (l) => l.replyRemindersEnableTitle,
    about: (l) => l.replyRemindersRowSubtitleOff,
    keys: const ['${WeftSettings.notifyReplyReminders}#enabled'],
    words:
        'reply reminders|antworterinnerungen|erinnerungen zum antworten|'
        'recordatorios de respuesta|rappels de réponse|'
        'lembretes de resposta|जवाब के रिमाइंडर|回复提醒|تذكيرات الرد',
    control: _reminder((s) => s.enabled, (s, on) => s.copyWith(enabled: on)),
    brings: (ref, l, on) =>
        on == true && ref.read(replyReminderSettingsProvider).askAi
        ? l.aiSettingBringsReminders(l.replyRemindersAskAiTitle)
        : null,
  ),
  SettingSpec(
    'reply_reminder_minutes',
    risk: SettingRisk.harmless,
    page: SettingPage.replyReminders,
    name: (l) => l.replyRemindersIntervalTitle,
    about: (l) => l.replyRemindersIntervalSubtitle,
    keys: const ['${WeftSettings.notifyReplyReminders}#intervalMinutes'],
    words: 'reminder interval|erinnerungsabstand',
    control: ChoiceControl(
      (ref, _) => ref.read(replyReminderSettingsProvider).interval.inMinutes,
      (ref, value, _) {
        ref
            .read(replyReminderSettingsProvider.notifier)
            .edit(
              (s) => s.copyWith(
                interval: Duration(minutes: (value as num).toInt()),
              ),
            );
        return true;
      },
      ordered: true,
      options: [
        for (final interval in kReplyReminderIntervals)
          SettingOption(
            interval.inMinutes,
            (l) => interval.inMinutes < 60
                ? l.replyRemindersEveryMinutes(interval.inMinutes)
                : l.replyRemindersEveryHours(interval.inHours),
            words: interval.inMinutes < 60
                ? '${interval.inMinutes} minutes|${interval.inMinutes} minuten'
                : '${interval.inHours} hours|${interval.inHours} hour|'
                      '${interval.inHours}h|${interval.inHours} stunden',
          ),
      ],
    ),
  ),
  SettingSpec(
    'reply_reminders_groups',
    risk: SettingRisk.harmless,
    page: SettingPage.replyReminders,
    name: (l) => l.replyRemindersIncludeGroupsTitle,
    keys: const ['${WeftSettings.notifyReplyReminders}#includeGroups'],
    control: _reminder(
      (s) => s.includeGroups,
      (s, on) => s.copyWith(includeGroups: on),
    ),
    tapFor: (_, value) => value == true,
    brings: (ref, l, value) => value == true && _aiChecksReplies(ref)
        ? l.aiSettingBringsMoreReminders(l.replyRemindersAskAiTitle)
        : null,
  ),
  SettingSpec(
    'reply_reminders_muted',
    risk: SettingRisk.harmless,
    page: SettingPage.replyReminders,
    name: (l) => l.replyRemindersIncludeMutedTitle,
    about: (l) => l.replyRemindersIncludeMutedSubtitle,
    keys: const ['${WeftSettings.notifyReplyReminders}#includeMuted'],
    control: _reminder(
      (s) => s.includeMuted,
      (s, on) => s.copyWith(includeMuted: on),
    ),
    tapFor: (_, value) => value == true,
    brings: (ref, l, value) => value == true && _aiChecksReplies(ref)
        ? l.aiSettingBringsMoreReminders(l.replyRemindersAskAiTitle)
        : null,
  ),
  SettingSpec(
    'reply_reminders_quiet_hours',
    risk: SettingRisk.harmless,
    page: SettingPage.replyReminders,
    name: (l) => l.replyRemindersQuietHoursTitle,
    about: (l) => l.replyRemindersQuietHoursSubtitle,
    keys: const ['${WeftSettings.notifyReplyReminders}#respectQuietHours'],
    control: _reminder(
      (s) => s.respectQuietHours,
      (s, on) => s.copyWith(respectQuietHours: on),
    ),
  ),
  SettingSpec(
    'reply_reminders_reactions',
    risk: SettingRisk.harmless,
    page: SettingPage.replyReminders,
    name: (l) => l.replyRemindersReactionsTitle,
    about: (l) => l.replyRemindersReactionsSubtitle,
    keys: const ['${WeftSettings.notifyReplyReminders}#reactionsCountAsReply'],
    control: _reminder(
      (s) => s.reactionsCountAsReply,
      (s, on) => s.copyWith(reactionsCountAsReply: on),
    ),
    // More messages are then waiting, and the AI reads them.
    tapFor: (ref, value) => value == false && _aiChecksReplies(ref),
    brings: (ref, l, value) => value == false && _aiChecksReplies(ref)
        ? l.aiSettingBringsMoreReminders(l.replyRemindersAskAiTitle)
        : null,
  ),
  SettingSpec(
    'reply_reminders_excluded',
    risk: SettingRisk.harmless,
    page: SettingPage.replyReminders,
    name: (l) => l.replyRemindersExcludedTitle,
    keys: const ['${WeftSettings.notifyReplyReminders}#excludedChats'],
  ),
  SettingSpec(
    'greetings_prepared',
    risk: SettingRisk.confirm,
    page: SettingPage.occasions,
    name: (l) => l.occasionsEnableTitle,
    about: (l) => l.occasionsEnableSubtitle,
    keys: const ['$kOccasionSettingsKey#enabled'],
    words: 'birthday reminders|geburtstagsgrüße|geburtstagserinnerungen',
    control: ToggleControl(
      (ref, _) => ref.read(occasionSettingsProvider).enabled,
      (ref, value, _) {
        ref
            .read(occasionSettingsProvider.notifier)
            .edit((s) => s.copyWith(enabled: value == true));
        return true;
      },
    ),
    brings: (ref, l, on) => on == true && _sendsGreetings(ref)
        ? l.aiSettingBringsGreetings(l.occasionsAutoSendTitle)
        : null,
  ),
  SettingSpec(
    'greetings_time',
    risk: SettingRisk.harmless,
    page: SettingPage.occasions,
    name: (l) => l.aiSettingGreetingTime,
    about: (l) => l.occasionsTimeSubtitle,
    keys: const ['$kOccasionSettingsKey#minuteOfDay'],
    control: TimeControl(
      (ref, _) => ref.read(occasionSettingsProvider).minuteOfDay,
      (ref, value, _) {
        ref
            .read(occasionSettingsProvider.notifier)
            .edit((s) => s.copyWith(minuteOfDay: (value as num).toInt()));
        return true;
      },
    ),
    // It is the time at which they go out.
    tapFor: (ref, _) =>
        ref.read(occasionSettingsProvider).enabled && _sendsGreetings(ref),
    brings: (ref, l, _) =>
        ref.read(occasionSettingsProvider).enabled && _sendsGreetings(ref)
        ? l.aiSettingBringsGreetings(l.occasionsAutoSendTitle)
        : null,
  ),
  SettingSpec(
    'greetings_auto_send',
    risk: SettingRisk.confirm,
    page: SettingPage.occasions,
    name: (l) => l.occasionsAutoSendTitle,
    about: (l) => l.occasionsAutoSendSubtitle,
    keys: const [
      '$kOccasionSettingsKey#autoSend',
      '$kOccasionSettingsKey#autoSendChats',
      '$kOccasionSettingsKey#manualOnlyChats',
    ],
    words: 'send greetings automatically|grüße automatisch senden',
  ),
  SettingSpec(
    'greetings_holidays',
    risk: SettingRisk.harmless,
    page: SettingPage.occasions,
    name: (l) => l.occasionsHolidaysTitle,
    about: (l) => l.occasionsHolidaysSubtitle,
    keys: const [
      '$kOccasionSettingsKey#holidays',
      '$kOccasionSettingsKey#holidayChats',
      '$kOccasionSettingsKey#templates',
    ],
  ),
];

final List<SettingSpec> _todos = [
  SettingSpec(
    'todo_order',
    risk: SettingRisk.harmless,
    page: SettingPage.settings,
    name: (l) => l.todoOrderTooltip,
    keys: const [TodoSettings.order],
    words: 'sort to-dos|to-do order|aufgaben sortieren|sortierung der aufgaben',
    control: _pick(
      TodoSettings.order,
      fallback: TodoOrder.smart.name,
      options: [
        SettingOption(TodoOrder.smart.name, (l) => l.todoOrderSmart),
        SettingOption(TodoOrder.day.name, (l) => l.todoOrderDay),
        SettingOption(TodoOrder.chat.name, (l) => l.todoOrderChat),
        SettingOption(TodoOrder.mine.name, (l) => l.todoOrderMine),
      ],
    ),
  ),
  SettingSpec(
    'todo_auto_priority',
    risk: SettingRisk.harmless,
    page: SettingPage.settings,
    name: (l) => l.todoAutoPriorityTitle,
    about: (l) => l.todoAutoPrioritySubtitle,
    keys: const [TodoSettings.autoPriority],
    control: _flag(TodoSettings.autoPriority, fallback: true),
  ),
  SettingSpec(
    'todo_points',
    risk: SettingRisk.confirm,
    page: SettingPage.settings,
    name: (l) => l.todoGamificationTitle,
    about: (l) => l.todoGamificationSubtitle,
    keys: const [TodoGamificationSettings.enabled],
    words:
        'points|gamification|punkte|puntos|points et stats|pontos|अंक|积分|'
        'النقاط',
    control: _flag(
      TodoGamificationSettings.enabled,
      fallback: true,
      then: _noteShareChange,
    ),
    brings: (ref, l, on) =>
        on == true && ref.read(todoGamificationProvider).shareChoice
        ? l.aiSettingBringsPoints(l.todoShareTitle)
        : null,
  ),
  SettingSpec(
    'todo_weekly_goal',
    risk: SettingRisk.harmless,
    page: SettingPage.settings,
    name: (l) => l.todoStatsWeeklyGoal,
    keys: const [TodoGamificationSettings.weeklyGoal],
    words:
        'weekly goal|wochenziel|objetivo semanal|objectif hebdomadaire|'
        'meta semanal|साप्ताहिक लक्ष्य|每周目标|الهدف الأسبوعي',
    control: NumberControl(
      (ref, _) => ref.read(todoGamificationProvider).weeklyGoal,
      (ref, value, _) => _store(
        ref,
        (s) => s.setString(TodoGamificationSettings.weeklyGoal, '$value'),
      ),
      min: kTodoMinWeeklyGoal,
      max: kTodoMaxWeeklyGoal,
      step: 5,
      normal: kTodoDefaultWeeklyGoal,
    ),
  ),
  SettingSpec(
    'todo_share_points',
    risk: SettingRisk.confirm,
    page: SettingPage.settings,
    name: (l) => l.todoShareTitle,
    about: (l) => l.todoShareSubtitle,
    keys: const [TodoGamificationSettings.share],
    words: 'leaderboard|share points|rangliste|punkte teilen',
    control: _flag(TodoGamificationSettings.share, then: _noteShareChange),
  ),
  SettingSpec(
    'detect_appointments',
    risk: SettingRisk.harmless,
    page: SettingPage.chats,
    name: (l) => l.settingsAgendaTitle,
    about: (l) => l.settingsAgendaSubtitle,
    keys: const [WeftSettings.agendaDetect],
    control: _flag(WeftSettings.agendaDetect, fallback: true),
    // A model may read along: see [_bringsAppointments].
    tapFor: (_, value) => value == true,
    brings: (ref, l, on) => on == true ? _bringsAppointments(ref, l) : null,
  ),
];

final List<SettingSpec> _privacy = [
  SettingSpec(
    'read_receipts',
    risk: SettingRisk.confirm,
    page: SettingPage.privacy,
    name: (l) => l.settingsReadReceiptsTitle,
    about: (l) => l.settingsReadReceiptsSubtitle,
    keys: const [WeftSettings.sendReadReceipts],
    words:
        'read receipts|read receipt|blue ticks|lesebestätigung|'
        'lesebestätigungen|blaue haken|confirmaciones de lectura|'
        'confirmación de lectura|accusés de lecture|'
        'confirmations de lecture|confirmações de leitura|'
        'confirmação de leitura|रीड रिसीट|已读回执|已读|إشعارات القراءة|'
        'مؤشرات القراءة|تأكيد القراءة',
    control: _flag(WeftSettings.sendReadReceipts, fallback: true),
  ),
  SettingSpec(
    'online_status',
    risk: SettingRisk.confirm,
    page: SettingPage.privacy,
    name: (l) => l.settingsSharePresenceTitle,
    about: (l) => l.settingsSharePresenceSubtitle,
    keys: const [WeftSettings.sharePresence],
    words:
        'online status|presence|onlinestatus|online-status|estado en línea|'
        'statut en ligne|status online|ऑनलाइन स्थिति|在线状态|حالة الاتصال',
    control: _flag(WeftSettings.sharePresence, fallback: true),
    available: (_) => !kNoMatrix,
  ),
  SettingSpec(
    'address_book_names',
    risk: SettingRisk.confirm,
    page: SettingPage.privacy,
    name: (l) => l.settingsContactNamesTitle,
    about: (l) => l.settingsContactNamesSubtitle,
    keys: const [WeftSettings.useDeviceContactNames],
    words: 'address book|contact names|adressbuch|kontaktnamen',
    control: ToggleControl(
      (ref, _) => storesOrNull(
        ref,
      )?.settings.getBool(WeftSettings.useDeviceContactNames),
      (ref, value, _) async {
        final settings = storesOrNull(ref)?.settings;
        if (settings == null) return false;
        if (value == true) {
          final access = await enableDeviceContacts(
            settings,
            onChanged: ref.read(settingsRevisionProvider.notifier).bump,
          );
          return access == ContactsAccess.granted;
        }
        return _store(
          ref,
          (s) => s.setBool(WeftSettings.useDeviceContactNames, value: false),
        );
      },
    ),
  ),
  SettingSpec(
    'usage_statistics',
    risk: SettingRisk.confirm,
    page: SettingPage.privacy,
    name: (l) => l.settingsUsageStatsTitle,
    about: (l) => l.usageStatsConsentBody,
    keys: const [WeftSettings.usageAllowed, WeftSettings.usageStats],
    words:
        'statistics|usage statistics|telemetry|nutzungsstatistik|statistiken|'
        'estadísticas|statistiques|estatísticas|आँकड़े|统计|الإحصاءات|الإحصائيات',
    control: ToggleControl(
      (ref, _) {
        final settings = storesOrNull(ref)?.settings;
        return settings == null
            ? null
            : UsageConsent.of(settings) != UsageConsent.none;
      },
      // The same answer the switch and the question write.
      (ref, value, _) =>
          _store(ref, (s) => answerUsageStats(s, allowed: value == true)),
    ),
    keep: _usageKept,
    available: (_) => !kDemoMode,
  ),
  SettingSpec(
    'link_previews',
    risk: SettingRisk.confirm,
    page: SettingPage.linkPreviews,
    name: (l) => l.linkPreviewsShowTitle,
    about: (l) => l.linkPreviewsShowSubtitle,
    keys: const [WeftSettings.linkPreviewEnabled],
    words:
        'link previews|linkvorschau|linkvorschauen|link-vorschau|'
        'vistas previas de enlaces|aperçus des liens|prévias de links|'
        'लिंक प्रीव्यू|链接预览|معاينات الروابط|معاينة الروابط',
    control: _flag(
      WeftSettings.linkPreviewEnabled,
      fallback: true,
      then: _forgetPreviews,
    ),
  ),
  SettingSpec(
    'link_previews_encrypted',
    risk: SettingRisk.confirm,
    page: SettingPage.linkPreviews,
    name: (l) => l.linkPreviewsEncryptedTitle,
    about: (l) => l.linkPreviewsEncryptedWarning,
    keys: const [WeftSettings.linkPreviewEncryptedRooms],
    control: _flag(
      WeftSettings.linkPreviewEncryptedRooms,
      then: _forgetPreviews,
    ),
  ),
  SettingSpec(
    'link_preview_networks',
    risk: SettingRisk.confirm,
    page: SettingPage.linkPreviews,
    name: (l) => l.settingsNetworksSectionTitle,
    keys: const [WeftSettings.linkPreviewExcludedNetworks],
  ),
  SettingSpec(
    'home_screen_widgets',
    risk: SettingRisk.confirm,
    page: SettingPage.surfaces,
    name: (l) => l.surfacesWidgetsTitle,
    about: (l) => l.surfacesWidgetsSubtitle,
    keys: const [WeftSettings.snapshotWidgets],
    words: 'widgets|widget',
    control: _snapshot((s) => s.widgets, (s, on) => s.copyWith(widgets: on)),
  ),
  SettingSpec(
    'watch',
    risk: SettingRisk.confirm,
    page: SettingPage.surfaces,
    name: (l) => l.surfacesWatchTitle,
    about: (l) => l.surfacesWatchSubtitle,
    keys: const [WeftSettings.snapshotWatch],
    words: 'watch|smartwatch|uhr',
    control: _snapshot((s) => s.watch, (s, on) => s.copyWith(watch: on)),
  ),
  SettingSpec(
    'widget_message_text',
    risk: SettingRisk.confirm,
    page: SettingPage.surfaces,
    name: (l) => l.surfacesPreviewsTitle,
    about: (l) => l.surfacesPreviewsSubtitle,
    keys: const [WeftSettings.snapshotPreviews],
    control: _snapshot(
      (s) => s.includePreviews,
      (s, on) => s.copyWith(includePreviews: on),
    ),
  ),
  SettingSpec(
    'widget_names',
    risk: SettingRisk.confirm,
    page: SettingPage.surfaces,
    name: (l) => l.surfacesNamesTitle,
    keys: const [WeftSettings.snapshotSenderNames],
    control: _snapshot(
      (s) => s.includeSenderNames,
      (s, on) => s.copyWith(includeSenderNames: on),
    ),
  ),
  SettingSpec(
    'widget_networks',
    risk: SettingRisk.confirm,
    page: SettingPage.surfaces,
    name: (l) => l.settingsSurfacesTitle,
    about: (l) => l.surfacesNetworksSubtitle,
    keys: const [WeftSettings.snapshotExcludedNetworks],
  ),
];

/// The AI features with a page of their own.
SettingPage _featurePage(AiFeatureSwitch feature) => switch (feature) {
  AiFeatureSwitch.replyCheck => SettingPage.replyReminders,
  AiFeatureSwitch.companion => SettingPage.companion,
  AiFeatureSwitch.personMemory ||
  AiFeatureSwitch.memoryLearning => SettingPage.personMemory,
  _ => SettingPage.aiFeatures,
};

const Map<AiFeatureSwitch, String> _featureWords = {
  AiFeatureSwitch.replySuggestions:
      'smart replies|suggested replies|antwortvorschläge',
  AiFeatureSwitch.replyDraft: 'ai button|ki-knopf|ki knopf',
  AiFeatureSwitch.companion: 'companion|begleiter|ki-begleiter',
  AiFeatureSwitch.autoReply:
      'auto reply|auto replies|auto-reply|automatic replies|autoantwort|'
      'automatische antworten|respuestas automáticas|réponses automatiques|'
      'respostas automáticas|自动回复|الرد التلقائي',
  AiFeatureSwitch.translation: 'message translation',
  AiFeatureSwitch.todo: 'todo assistant|to-do assistant|aufgabenassistent',
  AiFeatureSwitch.personMemory: 'person memory|personengedächtnis',
  AiFeatureSwitch.transcription: 'transcription|transkription',
  AiFeatureSwitch.smartSearch: 'semantic search|semantische suche',
};

final List<SettingSpec> _ai = [
  // What a model reads and whom it may write to: privacy, each of them.
  for (final feature in AiFeatureSwitch.values)
    SettingSpec(
      'ai_${_snake(feature.name)}',
      risk: SettingRisk.confirm,
      page: _featurePage(feature),
      name: (l) => aiFeatureTitle(l, feature),
      about: (l) => aiFeatureBody(l, feature),
      keys: [
        feature == AiFeatureSwitch.replyCheck
            ? '${feature.setting}#askAi'
            : feature.setting,
      ],
      words: _featureWords[feature] ?? '',
      control: _feature(feature),
    ),
  SettingSpec(
    'ai_source',
    risk: SettingRisk.confirm,
    page: SettingPage.ai,
    name: (l) => l.endpointsLlmProvider,
    about: (l) => l.aiWhereSubtitle,
    keys: const [WeftSettings.aiSource],
    words:
        'ai model|ai server|ai provider|ki-modell|ki modell|ki-server|modelo de ia|'
        'modèle d’ia|ai模型|نموذج الذكاء الاصطناعي',
    control: ChoiceControl(
      (ref, _) => switch (storesOrNull(ref)?.settings) {
        final settings? => aiMainSourceOf(
          settings,
          sennitAiEnabled: ref.read(sennitAiEnabledProvider),
        ).id,
        null => null,
      },
      (ref, value, _) {
        final source = AiSource.fromId('$value');
        final stores = storesOrNull(ref);
        if (source == null || stores == null || !_sourceReady(ref, source)) {
          return false;
        }
        changeAiSources(stores, (s) => setAiMainSource(s, source));
        ref.read(settingsRevisionProvider.notifier).bump();
        return true;
      },
      options: [
        SettingOption(
          AiSource.sennitAi.id,
          (l) => l.endpointsLlmProviderSennitAi,
          ready: (ref) => _sourceReady(ref, AiSource.sennitAi),
        ),
        SettingOption(
          AiSource.onDevice.id,
          (l) => l.endpointsLlmProviderOnDevice,
          ready: (ref) => _sourceReady(ref, AiSource.onDevice),
          words: 'local|on device|on my phone|lokal|auf dem gerät',
        ),
        SettingOption(
          AiSource.server.id,
          (l) => l.aiSourceServerTitle,
          ready: (ref) => _sourceReady(ref, AiSource.server),
          words: 'my server|own server|mein server|eigener server',
        ),
      ],
    ),
  ),
  SettingSpec(
    'ai_read_pictures',
    risk: SettingRisk.confirm,
    page: SettingPage.aiPrivacy,
    name: (l) => l.aiReadImagesTitle,
    about: (l) => l.aiReadImagesSubtitle,
    keys: const [WeftSettings.aiReadImages],
    control: _flag(WeftSettings.aiReadImages, fallback: true),
  ),
  SettingSpec(
    'transcribe_automatically',
    risk: SettingRisk.confirm,
    page: SettingPage.aiAdvanced,
    name: (l) => l.endpointsAutoTranscribeTitle,
    about: (l) => l.endpointsAutoTranscribeSubtitle,
    keys: const [WeftSettings.transcriptionAutoRun],
    control: _flag(WeftSettings.transcriptionAutoRun),
  ),
  SettingSpec(
    'transcription_language',
    risk: SettingRisk.harmless,
    page: SettingPage.aiAdvanced,
    name: (l) => l.endpointsTranscriptionLanguageField,
    about: (l) => l.endpointsTranscriptionLanguageHelper,
    keys: const [WeftSettings.transcriptionLanguage],
  ),
  SettingSpec(
    'transcription_networks',
    risk: SettingRisk.confirm,
    page: SettingPage.aiAdvanced,
    name: (l) => l.aiCapabilityVoice,
    about: (l) => l.aiVoiceNetworksSubtitle,
    keys: const [
      WeftSettings.transcriptionExcludedNetworks,
      WeftSettings.remoteExcludedNetworks,
    ],
  ),
  SettingSpec(
    'ai_sources_apart',
    risk: SettingRisk.confirm,
    page: SettingPage.aiAdvanced,
    name: (l) => l.aiAdvancedTitle,
    about: (l) => l.aiAdvancedSubtitle,
    keys: const [
      WeftSettings.aiSourceChat,
      WeftSettings.aiSourceSearch,
      WeftSettings.aiSourceVoice,
      WeftSettings.onDeviceLlmModel,
      WeftSettings.onDeviceLlmMobileData,
      WeftSettings.embeddingLocalModel,
      WeftSettings.transcriptionLocalModel,
      WeftSettings.sennitAi,
      WeftSettings.sennitAiFree,
    ],
  ),
  SettingSpec(
    'auto_reply_rules',
    risk: SettingRisk.confirm,
    page: SettingPage.autoReply,
    name: (l) => l.autoReplyRulesTitle,
    about: (l) => l.autoReplyRulesSubtitle,
    keys: const [WeftSettings.autoReplyRules],
  ),
  SettingSpec(
    'quick_messages',
    risk: SettingRisk.harmless,
    page: SettingPage.quickMessages,
    name: (l) => l.quickMessageSheetTitle,
    about: (l) => l.quickMessagesSettingsSubtitle,
    keys: const [WeftSettings.quickMessages],
  ),
  SettingSpec(
    'ai_prompts',
    risk: SettingRisk.never,
    page: SettingPage.aiFeatures,
    name: (l) => l.aiPromptsSectionTitle,
    about: (l) => l.aiPromptsSectionIntro,
  ),
  SettingSpec(
    'memory_from_encrypted_chats',
    risk: SettingRisk.never,
    page: SettingPage.personMemory,
    name: (l) => l.personMemoryEncryptedTitle,
    about: (l) => l.personMemoryEncryptedSubtitle,
    keys: const [WeftSettings.personMemoryEncryptedChats],
  ),
  SettingSpec(
    'calendar_for_ai',
    risk: SettingRisk.confirm,
    page: SettingPage.integrations,
    name: (l) => l.integrationsCalendarForAiTitle,
    about: (l) => l.integrationsCalendarForAiSubtitle,
    keys: const [WeftSettings.calendarForAi, WeftSettings.calendarNativeForAi],
  ),
];

final List<SettingSpec> _companionOwn = [
  SettingSpec(
    'companion_personality',
    risk: SettingRisk.harmless,
    page: SettingPage.companion,
    name: (l) => l.companionPersonalityTitle,
    about: (l) => l.companionPersonalitySubtitle,
    keys: const [
      '$kCompanionSettingsKey#personality',
      '$kCompanionSettingsKey#custom',
    ],
    words:
        'personality|persönlichkeit|personalidad|personnalité|'
        'personalidade|व्यक्तित्व|性格|الشخصية',
    control: ChoiceControl(
      (ref, _) => _companion(ref).personality.id,
      _companionSet(
        (now, value) =>
            now.copyWith(personality: CompanionPersonality.fromId(value)),
      ),
      options: [
        SettingOption('warm', (l) => l.companionPersonalityWarm),
        SettingOption('cheerful', (l) => l.companionPersonalityCheerful),
        SettingOption('calm', (l) => l.companionPersonalityCalm),
        SettingOption('curious', (l) => l.companionPersonalityCurious),
        SettingOption(
          'custom',
          (l) => l.companionPersonalityCustom,
          hidden: true,
        ),
      ],
    ),
  ),
  SettingSpec(
    'companion_writes_first',
    risk: SettingRisk.confirm,
    page: SettingPage.companion,
    name: (l) => l.companionReachOutTitle,
    about: (l) => l.companionReachOutSubtitle,
    keys: const ['$kCompanionSettingsKey#frequency'],
    words:
        'write to me less|write to me more|write first|schreib mir seltener|'
        'schreib mir öfter',
    control: ChoiceControl(
      (ref, _) => _companion(ref).frequency.id,
      _companionSet(
        (now, value) =>
            now.copyWith(frequency: CompanionFrequency.fromId(value)),
      ),
      ordered: true,
      options: [
        SettingOption('never', (l) => l.companionFrequencyNever, words: 'off'),
        SettingOption('rarely', (l) => l.companionFrequencyRarely),
        SettingOption('few', (l) => l.companionFrequencyFew),
        SettingOption('daily', (l) => l.companionFrequencyDaily),
      ],
    ),
  ),
  SettingSpec(
    'companion_quiet_hours',
    risk: SettingRisk.harmless,
    page: SettingPage.companion,
    name: (l) => l.aiSettingCompanionQuiet,
    about: (l) => l.companionQuietSubtitle,
    keys: const [
      '$kCompanionSettingsKey#quiet_start',
      '$kCompanionSettingsKey#quiet_end',
    ],
    control: HoursControl(
      (ref, _) => switch (_companion(ref)) {
        final s when s.quietStart == s.quietEnd => false,
        final s => [s.quietStart, s.quietEnd],
      },
      _companionSet(
        (now, value) => value is List
            ? now.copyWith(
                quietStart: (value[0] as num).toInt(),
                quietEnd: (value[1] as num).toInt(),
              )
            : now.copyWith(quietStart: 0, quietEnd: 0),
      ),
      usual: const [21 * 60, 9 * 60],
    ),
    keep: _companionQuietKept,
  ),
  SettingSpec(
    'companion_name',
    risk: SettingRisk.confirm,
    page: SettingPage.companion,
    name: (l) => l.companionNameTitle,
    keys: const ['$kCompanionSettingsKey#name'],
  ),
  SettingSpec(
    'companion_memory',
    risk: SettingRisk.never,
    page: SettingPage.companion,
    name: (l) => l.companionMemoryTitle(l.companionTitle),
  ),
];

final List<SettingSpec> _elsewhere = [
  SettingSpec(
    'tips',
    risk: SettingRisk.harmless,
    page: SettingPage.discover,
    name: (l) => l.discoverTipsSwitch,
    about: (l) => l.discoverTipsSwitchHint,
    keys: const [WeftSettings.tipsEnabled],
    words:
        'tips|hints|tipps|hinweise|consejos|sugerencias|astuces|conseils|'
        'dicas|सुझाव|टिप्स|提示|小贴士|نصائح|تلميحات',
    control: _flag(WeftSettings.tipsEnabled, fallback: true),
    available: (ref) => ref.read(tipsSupportedProvider),
  ),
  SettingSpec(
    'show_advanced',
    risk: SettingRisk.harmless,
    page: SettingPage.settings,
    name: (l) => l.settingsShowAdvancedTitle,
    about: (l) => l.settingsShowAdvancedOff,
    keys: const [WeftSettings.showAdvanced, WeftSettings.advancedStart],
    words:
        'advanced settings|erweiterte einstellungen|ajustes avanzados|'
        'réglages avancés|configurações avançadas|एडवांस सेटिंग|高级设置|'
        'الإعدادات المتقدمة',
    control: ToggleControl(
      (ref, _) =>
          storesOrNull(ref) == null ? null : ref.read(showAdvancedProvider),
      (ref, value, _) => _store(
        ref,
        (s) => s.setBool(WeftSettings.showAdvanced, value: value == true),
      ),
    ),
  ),
  SettingSpec(
    'update_notices',
    risk: SettingRisk.harmless,
    page: SettingPage.updates,
    name: (l) => l.updatesNotifyTitle,
    keys: const [WeftSettings.updateNotify],
    control: ToggleControl(
      (ref, _) => storesOrNull(
        ref,
      )?.settings.getBool(WeftSettings.updateNotify, fallback: true),
      (ref, value, _) async {
        await ref
            .read(updateControllerProvider.notifier)
            .setNotify(value: value == true);
        return true;
      },
    ),
    tapFor: (_, value) => value == false,
  ),
  SettingSpec(
    'beta_updates',
    risk: SettingRisk.confirm,
    page: SettingPage.updates,
    name: (l) => l.updatesBetaTitle,
    about: (l) => l.updatesBetaSubtitle,
    keys: const [WeftSettings.updateBeta],
  ),
  SettingSpec(
    'phone_calendar',
    risk: SettingRisk.confirm,
    page: SettingPage.calendar,
    name: (l) => l.deviceCalendarTitle,
    about: (l) => l.deviceCalendarSubtitle,
    keys: const [
      WeftSettings.calendarNativeRead,
      WeftSettings.calendarNativeTarget,
      WeftSettings.calendarMirror,
      WeftSettings.calendarMirrorSubscribed,
    ],
  ),
];

/// What nobody but the user changes, on its page. Nothing about what they
/// are set to is told either.
final List<SettingSpec> _onlyTheUser = [
  SettingSpec(
    'app_lock',
    risk: SettingRisk.never,
    page: SettingPage.appLock,
    name: (l) => l.settingsAppLockTitle,
    about: (l) => l.settingsAppLockSubtitle,
    keys: const ['lock.enabled', 'lock.biometrics', 'lock.after_seconds'],
    words: 'pin|lock sennit|app-sperre|bloqueo de la app|verrouillage',
  ),
  SettingSpec(
    'screen_shield',
    risk: SettingRisk.never,
    page: SettingPage.privacy,
    name: (l) => l.settingsScreenShieldTitle,
    keys: const [WeftSettings.screenShield],
    words:
        'screenshots|screen capture|screen recording|bildschirmfotos|'
        'capturas de pantalla|captures d’écran|capturas de tela|स्क्रीनशॉट|'
        '截图|截屏|لقطات الشاشة',
  ),
  SettingSpec(
    'recovery_key',
    risk: SettingRisk.never,
    page: SettingPage.security,
    name: (l) => l.securityYourKeyTitle,
    about: (l) => l.securityRecoverySubtitle,
    words:
        'recovery key|wiederherstellungsschlüssel|clave de recuperación|'
        'clé de récupération|chave de recuperação|रिकवरी की|恢复密钥|مفتاح الاسترداد',
  ),
  SettingSpec(
    'encryption',
    risk: SettingRisk.never,
    page: SettingPage.security,
    name: (l) => l.settingsEncryptionTitle,
    about: (l) => l.settingsEncryptionSubtitle,
    words:
        'verification|cross-signing|verifizierung|verificación|'
        'vérification|verificação|सत्यापन|验证|التحقق',
  ),
  SettingSpec(
    'backup',
    risk: SettingRisk.never,
    page: SettingPage.backup,
    name: (l) => l.settingsBackupTitle,
    about: (l) => l.settingsBackupSubtitle,
  ),
  SettingSpec(
    'devices',
    risk: SettingRisk.never,
    page: SettingPage.devices,
    name: (l) => l.settingsDevicesTitle,
    about: (l) => l.settingsDevicesSubtitle,
    words:
        'sign out|log out|logout|abmelden|cerrar sesión|déconnexion|'
        'se déconnecter|sair da conta|लॉग आउट|退出登录|登出|تسجيل الخروج',
  ),
  SettingSpec(
    'sync_between_devices',
    risk: SettingRisk.never,
    page: SettingPage.deviceSync,
    name: (l) => l.settingsDeviceSyncTitle,
    about: (l) => l.settingsDeviceSyncSubtitle,
    keys: const [WeftSettings.syncEnabled, WeftSettings.syncSecrets],
  ),
  SettingSpec(
    'messengers',
    risk: SettingRisk.never,
    page: SettingPage.messengers,
    name: (l) => l.settingsBridgesTitle,
    about: (l) => l.settingsBridgesSubtitle,
    words:
        'accounts|connect whatsapp|konten|cuentas|comptes|contas|खाते|账号|'
        'الحسابات',
  ),
  SettingSpec(
    'integrations',
    risk: SettingRisk.never,
    page: SettingPage.integrations,
    name: (l) => l.settingsIntegrationsTitle,
    about: (l) => l.settingsIntegrationsSubtitle,
    keys: const [
      WeftSettings.homeAssistantUrl,
      WeftSettings.paperlessUrl,
      'todo.ha_sync',
      'todo.ha_entity',
      'todo.ha_list',
      'reminders.enabled',
      'reminders.list',
    ],
  ),
  SettingSpec(
    'ai_server',
    risk: SettingRisk.never,
    page: SettingPage.ai,
    name: (l) => l.endpointsLlmTitle,
    about: (l) => l.endpointsLlmSubtitle,
    keys: const [
      WeftSettings.llmBaseUrl,
      WeftSettings.llmModel,
      WeftSettings.llmSuggestionModel,
      WeftSettings.llmModelLimits,
      WeftSettings.embeddingEnabled,
      WeftSettings.embeddingProvider,
      WeftSettings.embeddingBaseUrl,
      WeftSettings.embeddingModel,
      'search.embedding_dimensions',
      WeftSettings.transcriptionEnabled,
      WeftSettings.transcriptionProvider,
      WeftSettings.transcriptionBaseUrl,
      WeftSettings.transcriptionModel,
    ],
    words: 'api key|api-schlüssel|server address|serveradresse',
  ),
  SettingSpec(
    'search_by_meaning',
    // The consent to send messages to Sennit AI: the user's tap alone.
    risk: SettingRisk.never,
    page: SettingPage.ai,
    name: (l) => l.searchMeaningTitle,
    keys: const [WeftSettings.aiSearchConsent, WeftSettings.aiSearchSent],
    words: 'semantic search|bedeutungssuche|suche nach bedeutung',
  ),
  SettingSpec(
    'companion_tools',
    risk: SettingRisk.never,
    page: SettingPage.companion,
    name: (l) => l.companionToolsTitle,
    about: (l) => l.companionModeTitle,
    keys: const ['$kCompanionToolsKey#*'],
    words:
        'ai permissions|yolo|trusted chats|ki-rechte|berechtigungen der ki|'
        'permisos de la ia|autorisations de l’ia|permissões da ia|'
        'ai权限|صلاحيات الذكاء الاصطناعي',
  ),
  SettingSpec(
    'mcp_server',
    risk: SettingRisk.never,
    page: SettingPage.mcp,
    name: (l) => l.settingsMcpTitle,
    about: (l) => l.settingsMcpSubtitle,
    keys: const [
      WeftSettings.mcpEnabled,
      WeftSettings.mcpPort,
      WeftSettings.mcpTunnelEnabled,
      'mcp.api_keys',
    ],
    words: 'mcp|api keys|tunnel',
  ),
  SettingSpec(
    'sennit_web',
    risk: SettingRisk.never,
    page: SettingPage.sennitWeb,
    name: (l) => l.settingsSennitWebTitle,
    about: (l) => l.settingsSennitWebSubtitle,
    keys: const ['web.paired', 'web.relay_url'],
  ),
  SettingSpec(
    'sms',
    risk: SettingRisk.never,
    page: SettingPage.sms,
    name: (l) => l.settingsSmsTitle,
    about: (l) => l.settingsSmsSubtitle,
  ),
  SettingSpec(
    'purchases',
    risk: SettingRisk.never,
    page: SettingPage.pro,
    name: (l) => l.proTitle,
    words:
        'purchase|subscription|buy pro|kaufen|abo|abonnement|suscripción|'
        'assinatura|सदस्यता|订阅|购买|الاشتراك',
  ),
  SettingSpec(
    'profile_picture',
    risk: SettingRisk.never,
    page: SettingPage.profilePicture,
    name: (l) => l.profilePictureTitle,
    about: (l) => l.profilePictureSettingsSubtitle,
    keys: const ['profile.picture'],
  ),
  SettingSpec(
    'disappearing_messages',
    // They delete.
    risk: SettingRisk.never,
    page: SettingPage.settings,
    name: (l) => l.retentionTitle,
    keys: const [WeftSettings.retentionPolicies],
  ),
  SettingSpec(
    'delete_account',
    risk: SettingRisk.never,
    page: SettingPage.deleteAccount,
    name: (l) => l.settingsDeleteAccountTitle,
    words:
        'delete my account|konto löschen|eliminar cuenta|'
        'supprimer le compte|excluir conta|खाता हटाएँ|删除账号|حذف الحساب',
  ),
];

String _snake(String name) =>
    name.replaceAllMapped(RegExp('[A-Z]'), (m) => '_${m[0]!.toLowerCase()}');
