import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/analytics/usage_consent.dart';
import 'package:weft/services/analytics/usage_list.dart';
import 'package:weft/services/analytics/usage_stats.dart';
import 'package:weft_domain/weft_domain.dart' show ChatNetwork;

/// What may be sent after a yes to the question asked now.
///
/// The lists here are written out on purpose. A change to one of them needs
/// the question, the switch, PRIVACY.md and the store forms to say so, and a
/// new question to everybody who said yes to less.
void main() {
  const always = {'app_version', 'platform'};
  const pages = {
    '/': <String>{},
    '/chat': {'chat'},
    '/chat-info': {
      'contact-profile',
      'group-members',
      'shared-media',
      'shared-links',
      'avatar-viewer',
      'merge',
    },
    '/media': {'media-viewer'},
    '/search': {'search'},
    '/new-chat': {'new-chat'},
    '/requests': {'requests'},
    '/threads': {'unread-threads'},
    '/saved-messages': {'saved-messages'},
    '/scheduled': {'scheduled'},
    '/broadcasts': {'broadcast-lists', 'broadcast-list-editor'},
    '/status': {'status-viewer'},
    '/call': {'call'},
    '/calendar': {'calendar', 'device-calendar'},
    '/todo': {'todo', 'todo-stats'},
    '/ai-companion': {'companion-chat'},
    '/messengers': {
      'bridges',
      'bridge-login-flow',
      'bridge-browser-sign-in',
      'sign-in-way',
    },
    '/discover': {'discover'},
    '/settings': {
      'settings',
      'main-screen-settings',
      'labels',
      'stickers',
      'storage',
      'surfaces',
      'updates',
      'integrations',
      'mcp',
      'profile-picture',
    },
    '/settings/ai': {
      'ai-settings',
      'ai-features',
      'ai-advanced',
      'ai-privacy',
      'ai-prompt',
      'models',
      'endpoints',
      'companion',
      'companion-memory',
      'companion-server',
    },
    '/settings/notifications': {'notifications', 'reply-reminders'},
    '/settings/security': {
      'security',
      'app-lock-settings',
      'devices',
      'verification',
      'link-previews',
    },
    '/settings/backup': {'backup'},
    '/settings/device-sync': {'device-sync'},
    '/settings/sennit-web': {'sennit-web'},
    '/settings/pro': {'pro'},
  };

  late List<({String name, String page, Map<String, String> props})> sent;
  setUp(() => sent = []);

  UsageStats stats({Map<String, String>? props}) => UsageStats(
    consent: () => UsageConsent.current,
    send: ({required name, required page, required props}) async =>
        sent.add((name: name, page: page, props: props)),
    props: props ?? const {'app_version': '1.0.54', 'platform': 'android'},
  );

  test('the events and their fields are these', () {
    expect(
      {
        for (final MapEntry(:key, :value) in kUsageList.entries)
          key: value.keys.toSet(),
      },
      {
        'App opened': {...always, 'system_version'},
        'pageview': always,
        'Bridge connected': {...always, 'network'},
        'AI used': {...always, 'feature'},
        'Device sync on': always,
      },
    );
    expect(kUsageList['AI used']!['feature'], {
      'translate',
      'quickMessage',
      'transcribe',
    });
    // Only versions are not picked from a list.
    expect(
      {
        for (final fields in kUsageList.values)
          for (final MapEntry(:key, :value) in fields.entries)
            if (value == null) key,
      },
      {'app_version', 'system_version'},
    );
  });

  test('the pages are these, and PRIVACY.md names each', () {
    expect({
      for (final page in UsagePage.values) page.path: page.screens,
    }, pages);
    final policy = File('../../PRIVACY.md').readAsStringSync();
    final named = policy.substring(
      policy.indexOf('- **Pages opened:**'),
      policy.indexOf('- **Messengers connected:**'),
    );
    expect({
      for (final match in RegExp('`(.+?)`').allMatches(named)) match[1],
    }, pages.keys.toSet());
  });

  test('every screen on the list is one the app has, in one place', () {
    final names = <String>{};
    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      for (final match in RegExp(
        r'^class _?(\w+?)(?:Screen|Page|View)? extends',
        multiLine: true,
      ).allMatches(file.readAsStringSync())) {
        names.add(
          match[1]!
              .split(RegExp('(?<=[a-z0-9])(?=[A-Z])'))
              .join('-')
              .toLowerCase(),
        );
      }
    }
    final listed = [for (final screens in pages.values) ...screens];
    expect(listed.toSet().difference(names), isEmpty);
    expect(listed.toSet(), hasLength(listed.length));
  });

  test('a new event, page, field or value is not sent', () {
    bool allowed({
      String name = 'AI used',
      String page = '/',
      Map<String, String> props = const {'feature': 'translate'},
    }) => onUsageList(name: name, page: page, props: props);
    expect(allowed(), isTrue);
    expect(allowed(name: 'Pro purchased', props: const {}), isFalse);
    expect(allowed(name: 'Connect stopped', props: const {}), isFalse);
    expect(allowed(name: 'New'), isFalse);
    expect(allowed(page: '/chat'), isFalse);
    expect(allowed(props: {'feature': 'summary'}), isFalse);
    expect(allowed(props: {'feature': 'translate', 'chat': 'a'}), isFalse);
    expect(allowed(props: {'app_version': 'of Anna'}), isFalse);
    expect(allowed(props: {'platform': 'web'}), isFalse);
    for (final page in ['/chat/!a:b.c', '/search?q=anna', '/whats-app', '']) {
      expect(
        allowed(name: kPageEvent, page: page, props: const {}),
        isFalse,
        reason: page,
      );
    }

    // And the same through the one way out.
    stats()
      ..screen('/some-new')
      ..screen('/chat/!a:b.c')
      ..proPurchased(ProPurchaseSource.store)
      ..connectStopped(ChatNetwork.signal, ConnectObstacle.code);
    stats(props: const {'account': 'a'}).deviceSyncOn();
    expect(sent, isEmpty);
    for (final network in ChatNetwork.values) {
      stats().bridgeConnected(network);
    }
    expect(sent, hasLength(ChatNetwork.values.length));
  });

  testWidgets('a chat, a search and a link carry nothing of theirs', (
    tester,
  ) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        navigatorObservers: [UsageStatsObserver(stats)],
        home: const SizedBox(),
      ),
    );
    // The first page is told by `CountsOpened`, and not a second time here.
    expect(sent, isEmpty);
    for (final (name, page) in <(String, Widget)>[
      ('/chat/!room:example.org', const ChatView('!room:example.org')),
      ('/search?q=anna', const SearchScreen('anna')),
      ('sennit://chat/@anna:example.org', const ChatView('@anna')),
      ('/person/anna', const AnnaScreen()),
    ]) {
      unawaited(
        navigator.currentState!.push(
          MaterialPageRoute<void>(
            settings: RouteSettings(name: name, arguments: name),
            builder: (_) => page,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }
    expect(
      [for (final event in sent) (event.name, event.page)],
      [('pageview', '/chat'), ('pageview', '/search'), ('pageview', '/chat')],
    );
    expect('$sent', isNot(contains('anna')));
    expect('$sent', isNot(contains('room')));
  });
}

/// Named as the app's own pages, which is what the count goes by.
class ChatView extends _Page {
  const ChatView(super.of, {super.key});
}

class SearchScreen extends _Page {
  const SearchScreen(super.of, {super.key});
}

/// One nobody put on the list.
class AnnaScreen extends _Page {
  const AnnaScreen({super.key}) : super('anna');
}

class _Page extends StatelessWidget {
  const _Page(this.of, {super.key});

  final String of;

  @override
  Widget build(BuildContext context) => Text(of);
}
