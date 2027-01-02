import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import '../../app/a11y.dart';
import '../../app/billing_providers.dart';
import '../../app/calendar_providers.dart';
import '../../app/home_assistant_providers.dart';
import '../../app/localisation.dart';
import '../../app/stores.dart';
import '../../services/agenda/ics_calendar.dart';
import '../../services/billing/entitlements.dart';
import '../../services/integrations/paperless.dart';
import 'pro_screen.dart' show pushProScreen;
import 'settings_section.dart';
import '../../app/secret_on_screen.dart';

/// The paperless-ngx client as settings describe it, or null when unset.
final paperlessProvider = Provider<PaperlessClient?>((ref) {
  ref.watch(settingsRevisionProvider);
  if (!proUnlocked(ref, ProFeature.integrations)) return null;
  final stores = storesOrNull(ref);
  if (stores == null) return null;

  final url = stores.settings.getString(WeftSettings.paperlessUrl);
  final token = stores.paperlessToken;
  final uri = url == null ? null : Uri.tryParse(url);
  if (uri == null || uri.host.isEmpty || token == null || token.isEmpty) {
    return null;
  }
  final client = PaperlessClient(baseUrl: uri, token: token);
  ref.onDispose(client.dispose);
  return client;
});

/// Opens [IntegrationsScreen] from elsewhere in the app, or the Pro screen
/// while it is locked.
void openIntegrations(BuildContext context, Ref ref) {
  if (!ref.read(proControllerProvider).unlocks(ProFeature.integrations)) {
    pushProScreen(context);
    return;
  }
  unawaited(
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const IntegrationsScreen())),
  );
}

/// Home Assistant, paperless-ngx and a shared calendar — all the user's own.
class IntegrationsScreen extends ConsumerStatefulWidget {
  const IntegrationsScreen({super.key});

  @override
  ConsumerState<IntegrationsScreen> createState() => _IntegrationsScreenState();
}

class _IntegrationsScreenState extends ConsumerState<IntegrationsScreen> {
  late final SettingsStore _settings = ref.read(storesProvider).settings;

  late final _haUrl = TextEditingController(
    text: _settings.getString(WeftSettings.homeAssistantUrl) ?? '',
  );
  final _haToken = TextEditingController();
  late final _paperlessUrl = TextEditingController(
    text: _settings.getString(WeftSettings.paperlessUrl) ?? '',
  );
  final _paperlessToken = TextEditingController();

  /// Shown in full rather than as a "keep the current one" blank like the
  /// tokens: an address is something people paste, check and correct, and
  /// clearing it is how the calendar is removed.
  ///
  /// One field per calendar, and always at least one to paste into.
  late final List<TextEditingController> _calendarUrls = [
    for (final line in _storedCalendarLines())
      TextEditingController(text: line),
  ];

  /// The links as this screen last showed them. What is saved is the change
  /// made here since, not the fields as a whole: another device may have
  /// synced a link in meanwhile, and that is not one the user removed.
  String? _calendarBase;
  late bool _calendarForAi = _settings.getBool(
    WeftSettings.calendarForAi,
    fallback: true,
  );

  String? _haStatus;
  String? _paperlessStatus;

  /// The last test's verdict on each calendar field, by its controller — a
  /// field added or removed since must not inherit its neighbour's.
  final Map<TextEditingController, ({String text, bool ok, bool retry})>
  _calendarStatus = {};
  bool _busy = false;

  List<String> _storedCalendarLines() {
    final lines = icsLinesOf(ref.read(storesProvider).calendarIcsUrl);
    return lines.isEmpty ? [''] : lines;
  }

  @override
  void initState() {
    super.initState();
    _calendarBase = ref.read(storesProvider).calendarIcsUrl;
    // A link whose calendar is down says so where it is listed.
    unawaited(_checkCalendars(_calendarUrls));
  }

  /// Loads the calendars behind [fields] and marks those that fail. The copy
  /// in memory answers when there is one, so opening the screen costs a
  /// request only for a calendar nothing has read yet.
  Future<void> _checkCalendars(List<TextEditingController> fields) async {
    final calendars = _sharedByUrl();
    await Future.wait([
      for (final field in [...fields])
        if (calendars[icsUriFrom(field.text)] case final calendar?)
          () async {
            var ok = true;
            try {
              await calendar.load();
            } on Object {
              ok = false;
            }
            // Typed over or removed while it loaded: no longer this link.
            if (!mounted ||
                !_calendarUrls.contains(field) ||
                icsUriFrom(field.text) != calendar.url) {
              return;
            }
            setState(() {
              if (ok) {
                _calendarStatus.remove(field);
              } else {
                _calendarStatus[field] = (
                  text: context.l10n.integrationsCalendarUnavailable,
                  ok: false,
                  retry: true,
                );
              }
            });
          }(),
    ]);
  }

  Map<Uri, IcsCalendar> _sharedByUrl() {
    final shared = ref.read(icsCalendarProvider);
    return {
      if (shared is IcsCalendarGroup)
        for (final calendar in shared.calendars) calendar.url: calendar,
    };
  }

  @override
  void dispose() {
    for (final controller in [
      _haUrl,
      _haToken,
      _paperlessUrl,
      _paperlessToken,
      ..._calendarUrls,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  /// Whether everything was kept.
  Future<bool> _save() async {
    final stores = ref.read(storesProvider);
    _settings.setString(WeftSettings.homeAssistantUrl, _haUrl.text.trim());
    _settings.setString(WeftSettings.paperlessUrl, _paperlessUrl.text.trim());
    if (_haToken.text.isNotEmpty) {
      await stores.setHomeAssistantToken(_haToken.text.trim());
    }
    if (_paperlessToken.text.isNotEmpty) {
      await stores.setPaperlessToken(_paperlessToken.text.trim());
    }
    // As typed, one per line, so an address that is not one yet is still
    // there to be corrected; only the fetchable ones are ever asked.
    final typed = [
      for (final field in _calendarUrls)
        if (field.text.trim().isNotEmpty) field.text.trim(),
    ].join('\n');
    var kept = true;
    if (typed != icsLinesOf(_calendarBase).join('\n')) {
      final next = mergeIcsLines(
        base: _calendarBase,
        mine: typed,
        theirs: stores.calendarIcsUrl,
      );
      try {
        await stores.setCalendarIcsUrl(next);
        _calendarBase = next;
      } on Object catch (error) {
        // The type only: a keychain error can quote what it was to store.
        debugPrint('weft: calendar links not saved: ${error.runtimeType}');
        kept = false;
      }
    }
    _settings.setBool(WeftSettings.calendarForAi, value: _calendarForAi);
    ref.read(settingsRevisionProvider.notifier).bump();
    if (mounted) {
      final l10n = context.l10n;
      showWeftMessage(
        context,
        kept ? l10n.commonSaved : l10n.integrationsCalendarNotSaved,
      );
      if (kept) _showSyncedLinks();
    }
    return kept;
  }

  /// Adds a field for every stored link this screen has none for: one another
  /// device added while it was open.
  void _showSyncedLinks() {
    final shown = {for (final field in _calendarUrls) field.text.trim()};
    final missing = [
      for (final line in icsLinesOf(_calendarBase))
        if (!shown.contains(line)) TextEditingController(text: line),
    ];
    // Also redraws the notice about lost links, which a save settles.
    setState(() => _calendarUrls.addAll(missing));
  }

  Future<void> _test() async {
    setState(() {
      _busy = true;
      _haStatus = null;
      _paperlessStatus = null;
      _calendarStatus.clear();
    });
    if (!await _save()) {
      if (mounted) setState(() => _busy = false);
      return;
    }

    final ha = ref.read(homeAssistantProvider);
    final paperless = ref.read(paperlessProvider);
    final haOk = ha == null ? null : await ha.probe();
    final paperlessOk = paperless == null ? null : await paperless.probe();

    // Each address on its own, through the very calendars the app will ask —
    // so the copy this test fetched is the one the next reply is written
    // from, and a dead link is named rather than failing all of them.
    final calendars = _sharedByUrl();
    final events = <TextEditingController, int?>{};
    await Future.wait([
      for (final field in _calendarUrls)
        if (calendars[icsUriFrom(field.text)] case final calendar?)
          () async {
            try {
              events[field] = (await calendar.load(force: true)).length;
            } on IcsFetchException catch (error) {
              debugPrint('weft: calendar test failed: $error');
              events[field] = null;
            }
          }(),
    ]);
    if (!mounted) return;
    final l10n = context.l10n;
    setState(() {
      _busy = false;
      for (final field in _calendarUrls) {
        if (field.text.trim().isEmpty) continue;
        final count = events[field];
        _calendarStatus[field] = !events.containsKey(field)
            ? (text: l10n.integrationsCalendarInvalid, ok: false, retry: false)
            : count == null
            ? (text: l10n.integrationsCalendarFailed, ok: false, retry: true)
            : (
                text: l10n.integrationsCalendarRead(count),
                ok: true,
                retry: false,
              );
      }
      _haStatus = switch (haOk) {
        null => 'Not configured.',
        true => 'Connected.',
        false => 'Could not reach it — check the URL and token.',
      };
      _paperlessStatus = switch (paperlessOk) {
        null => 'Not configured.',
        true => 'Connected.',
        false => 'Could not reach it — check the URL and token.',
      };
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: WeftAppBar(
        title: Text(context.l10n.integrationsTitle),
        actions: [
          TextButton(
            onPressed: _busy ? null : _save,
            child: Text(context.l10n.commonSave),
          ),
          const SizedBox(width: WeftSpace.sm),
        ],
      ),
      body: WeftReadingPane(
        child: SettingsList(
          padding: const EdgeInsets.all(WeftSpace.lg),
          children: [
            SettingsSectionHeader(
              title: context.l10n.integrationsHomeAssistantTitle,
              subtitle: context.l10n.integrationsHomeAssistantSubtitle,
              more: context.l10n.integrationsHomeAssistantMore,
            ),
            _field(
              _haUrl,
              context.l10n.settingsBaseUrlField,
              hint: 'http://homeassistant.local:8123',
            ),
            _field(
              _haToken,
              context.l10n.integrationsTokenField,
              secret: true,
              hint: context.l10n.settingsKeepCurrentTokenHint,
            ),
            if (_haStatus != null) _status(_haStatus!),
            const SizedBox(height: WeftSpace.xl),

            SettingsSectionHeader(
              title: context.l10n.integrationsPaperlessTitle,
              subtitle: context.l10n.integrationsPaperlessSubtitle,
            ),
            _field(
              _paperlessUrl,
              context.l10n.settingsBaseUrlField,
              hint: 'https://paperless.example',
            ),
            _field(
              _paperlessToken,
              context.l10n.integrationsApiTokenField,
              secret: true,
              hint: context.l10n.settingsKeepCurrentTokenHint,
            ),
            if (_paperlessStatus != null) _status(_paperlessStatus!),
            const SizedBox(height: WeftSpace.xl),

            SettingsSectionHeader(
              title: context.l10n.integrationsCalendarTitle,
              subtitle: context.l10n.integrationsCalendarSubtitle,
              more: context.l10n.integrationsCalendarMore,
            ),
            if (ref.read(storesProvider).calendarLinksLost)
              Row(
                children: [
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: WeftSpace.sm),
                      child: Text(
                        context.l10n.integrationsCalendarLinksLost,
                        style: context.text.bodyMedium?.copyWith(
                          color: context.colors.error,
                        ),
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () {
                      ref.read(storesProvider).forgetLostCalendarLinks();
                      ref.read(settingsRevisionProvider.notifier).bump();
                      setState(() {});
                    },
                    child: Text(context.l10n.personMemoryDismiss),
                  ),
                ],
              ),
            for (final field in _calendarUrls) ...[
              _field(
                field,
                context.l10n.integrationsCalendarUrlField,
                hint: 'webcal://calendar.example/basic.ics',
                // Whoever has the link reads the whole calendar.
                private: true,
                // The last field stays: clearing it is how the last calendar
                // is removed, and there must be somewhere to paste the next.
                onRemove: _calendarUrls.length > 1
                    ? () => _removeCalendar(field)
                    : null,
              ),
              if (_calendarStatus[field] case final status?)
                if (status.retry)
                  Row(
                    children: [
                      Expanded(child: _status(status.text, ok: false)),
                      TextButton(
                        onPressed: _busy
                            ? null
                            : () => unawaited(_checkCalendars([field])),
                        child: Text(context.l10n.settingsTryAgain),
                      ),
                    ],
                  )
                else
                  _status(status.text, ok: status.ok),
            ],
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                onPressed: _busy ? null : _addCalendar,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: Text(context.l10n.integrationsCalendarAdd),
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _calendarForAi,
              onChanged: (value) => setState(() => _calendarForAi = value),
              title: PrivacyGatedTitle(
                title: context.l10n.integrationsCalendarForAiTitle,
                warning: context.l10n.integrationsCalendarForAiWarning,
              ),
              subtitle: Text(context.l10n.integrationsCalendarForAiSubtitle),
            ),
            const SizedBox(height: WeftSpace.xl),

            FilledButton.tonalIcon(
              onPressed: _busy ? null : _test,
              icon: _busy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.network_check_rounded, size: 18),
              label: Text(context.l10n.integrationsSaveAndTest),
            ),
          ],
        ),
      ),
    );
  }

  Widget _status(String text, {bool? ok}) => Padding(
    padding: const EdgeInsets.only(bottom: WeftSpace.sm),
    child: Text(
      text,
      style: context.text.bodySmall?.copyWith(
        color: (ok ?? text == 'Connected.')
            ? context.palette.online
            : context.colors.onSurfaceVariant,
      ),
    ),
  );

  void _addCalendar() =>
      setState(() => _calendarUrls.add(TextEditingController()));

  void _removeCalendar(TextEditingController field) {
    setState(() {
      _calendarUrls.remove(field);
      _calendarStatus.remove(field);
    });
    // After the frame that stops showing it — a controller disposed while its
    // field is still mounted throws.
    WidgetsBinding.instance.addPostFrameCallback((_) => field.dispose());
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    String? hint,
    bool secret = false,

    /// Shown as typed, but kept out of screenshots like a [secret].
    bool private = false,
    VoidCallback? onRemove,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: WeftSpace.md),
      child: SecretOnScreen(
        secret: secret || private,
        child: TextField(
          controller: controller,
          inputFormatters: const [TabMovesFocusFormatter()],
          obscureText: secret,
          autocorrect: false,
          keyboardType: TextInputType.url,
          decoration: InputDecoration(
            labelText: label,
            hintText: hint,
            suffixIcon: onRemove == null
                ? null
                : IconButton(
                    onPressed: onRemove,
                    icon: const Icon(Icons.close_rounded),
                    tooltip: context.l10n.integrationsCalendarRemove,
                  ),
          ),
        ),
      ),
    );
  }
}
