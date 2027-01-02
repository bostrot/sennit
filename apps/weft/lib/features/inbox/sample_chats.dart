import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show NumberFormat;
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart' show WeftSettings;

import '../../app/apart_container.dart';
import '../../app/chat_target.dart';
import '../../app/first_start.dart';
import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../../app/sample_chats.dart';
import '../../app/settings.dart';
import '../../app/shortcuts.dart';
import '../../app/stores.dart';
import '../../app/todo_providers.dart' show todoListProvider;
import '../../data/sample_repository.dart';
import '../../services/todo/todo_store.dart';
import 'inbox_layout.dart';
import 'inbox_shell.dart';

/// Looking around in Sennit with invented chats, before there is an account.
///
/// The list, the conversation and the to-do cards are the app's own. What
/// they show and change is in a container of its own over a store in memory:
/// no account, no network, nothing kept. It is gone with this widget, and
/// nothing notes that it was open, so the next start is the welcome page.
class SampleChats extends ConsumerStatefulWidget {
  const SampleChats({
    super.key,
    required this.exits,
    required this.chatView,
    required this.todoPage,
    this.clock = DateTime.now,
  });

  final SampleChatsExits exits;

  /// The conversation screen and the to-do list, which are other features'.
  final ChatTargetViewBuilder chatView;
  final Widget Function(ValueChanged<String> onOpenChat) todoPage;
  final DateTime Function() clock;

  @override
  ConsumerState<SampleChats> createState() => _SampleChatsState();
}

class _SampleChatsState extends ConsumerState<SampleChats> {
  ({
    ProviderContainer container,
    WeftStores stores,
    SampleChatRepository chats,
  })?
  _sample;
  Locale? _locale;
  var _navigator = GlobalKey<NavigatorState>();
  final _heroes = MaterialApp.createMaterialHeroController();

  /// As the app looks once there is an account.
  late final WeftDesign _design = FirstStart(
    ref.read(storesProvider).settings,
  ).designAhead(ref.read(appearanceProvider).design);

  /// The conversation beside the list, where there is room for both.
  final _beside = ValueNotifier<String>(SampleChatRepository.mergedChatId);
  final _drafts = <String, String>{};

  late final _handle = ref.read(sampleChatsHandleProvider);
  var _explaining = false;

  @override
  void initState() {
    super.initState();
    _handle.register(this, () => unawaited(_explain()));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final locale = Localizations.localeOf(context);
    if (locale == _locale) return;
    _locale = locale;
    _close();
    final l10n = context.l10n;
    final now = widget.clock();
    final stores = WeftStores.inMemory()
      ..settings.setString(WeftSettings.design, _design.id);
    for (final todo in SampleChatRepository.todos(l10n, now)) {
      TodoStore.put(stores.settings, todo);
    }
    final chats = SampleChatRepository(l10n, now);
    _navigator = GlobalKey();
    _drafts.clear();
    _explaining = false;
    _sample = (
      stores: stores,
      chats: chats,
      container: apartContainer(
        stores: stores,
        repository: chats,
        clock: widget.clock,
      ),
    );
    if (_wide) unawaited(chats.markRead(_beside.value));
  }

  void _close() {
    final sample = _sample;
    if (sample == null) return;
    _sample = null;
    sample.container.dispose();
    sample.stores.dispose();
    unawaited(sample.chats.dispose());
  }

  @override
  void dispose() {
    _handle.release(this);
    _close();
    _beside.dispose();
    _heroes.dispose();
    super.dispose();
  }

  bool get _wide => MediaQuery.sizeOf(context).width >= kTwoPaneBreakpoint;

  void _open(String chatId) {
    unawaited(_sample?.chats.markRead(chatId));
    final navigator = _navigator.currentState;
    if (navigator == null) return;
    if (_wide) {
      _beside.value = chatId;
      navigator.popUntil((route) => route.isFirst);
    } else {
      unawaited(
        navigator.push(_SamplePage(builder: (_) => _conversation(chatId))),
      );
    }
  }

  /// Says that what a key or the menu bar asks for needs an account.
  Future<void> _explain() async {
    final context = _navigator.currentContext;
    if (context == null || _explaining) return;
    _explaining = true;
    final l10n = context.l10n;
    final create = await _askForAccount(
      context,
      l10n.sampleChatsWithAccount,
      l10n.sampleChatsConnectBody,
    );
    _explaining = false;
    if (create && mounted) widget.exits.onCreate();
  }

  /// The app's keys, which would otherwise reach the real app behind this.
  Map<Type, Action<Intent>> get _keys {
    final explain = WeftGuardedAction<Intent>(
      onInvoke: () => unawaited(_explain()),
    );
    final off = WeftGuardedAction<Intent>(
      onInvoke: () {},
      enabled: () => false,
    );
    return {
      FocusSearchIntent: explain,
      NewChatIntent: explain,
      OpenSettingsIntent: explain,
      NextChatIntent: off,
      PreviousChatIntent: off,
      NextUnreadChatIntent: off,
      PreviousUnreadChatIntent: off,
      ShowNetworkIntent: off,
      MarkAllReadIntent: off,
      MarkChatUnreadIntent: off,
      ShowShortcutsIntent: off,
      GoBackIntent: WeftGuardedAction<GoBackIntent>(
        onInvoke: () => unawaited(_navigator.currentState?.maybePop()),
        enabled: () => _navigator.currentState?.canPop() ?? false,
      ),
    };
  }

  void _openTodos() => unawaited(
    _navigator.currentState?.push(
      _SamplePage(builder: (_) => widget.todoPage(_open)),
    ),
  );

  Widget _conversation(String chatId) => _SampleConversation(
    key: ValueKey(chatId),
    chatId: chatId,
    repository: _sample!.chats,
    view: widget.chatView,
    drafts: _drafts,
  );

  @override
  Widget build(BuildContext context) {
    final sample = _sample!;
    final media = MediaQuery.of(context);
    final appearance = ref.watch(appearanceProvider);
    final theme = appearance
        .copyWith(design: _design)
        .themeFor(
          media.platformBrightness,
          highContrast: media.highContrast,
          reduceMotion: media.disableAnimations,
          surface: context.isMac ? WeftSurface.mac : WeftSurface.touch,
          pointer: context.hasPointer,
        );
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) async {
        if (popped) return;
        final went = await _navigator.currentState?.maybePop() ?? false;
        if (!went && mounted) widget.exits.onLeave();
      },
      child: Theme(
        data: theme,
        child: UncontrolledProviderScope(
          key: ObjectKey(sample),
          container: sample.container,
          child: Actions(
            actions: _keys,
            child: Column(
              children: [
                _SampleLine(exits: widget.exits),
                Expanded(
                  // A page hides what is painted before it from a screen
                  // reader. This keeps that to the pages, so the line is read.
                  child: Semantics(
                    container: true,
                    explicitChildNodes: true,
                    child: MediaQuery.removePadding(
                      context: context,
                      removeTop: true,
                      // Messages at the foot of the screen belong to these pages.
                      child: ScaffoldMessenger(
                        child: HeroControllerScope(
                          controller: _heroes,
                          child: Navigator(
                            key: _navigator,
                            onGenerateRoute: (_) => MaterialPageRoute<void>(
                              builder: (_) => _home(),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _home() => Builder(
    builder: (context) {
      final wide = MediaQuery.sizeOf(context).width >= kTwoPaneBreakpoint;
      final list = _SampleInbox(
        onOpen: _open,
        onOpenTodos: _openTodos,
        onCreate: widget.exits.onCreate,
        beside: wide ? _beside : null,
      );
      if (!wide) return list;
      return Row(
        children: [
          SizedBox(width: 380, child: list),
          const VerticalDivider(width: 1),
          Expanded(
            child: ValueListenableBuilder(
              valueListenable: _beside,
              builder: (_, chatId, _) => _conversation(chatId),
            ),
          ),
        ],
      );
    },
  );
}

/// A page over the list, which stays awake below it.
///
/// Under an opaque page the list would sleep and read what changed only when
/// the page goes, in the middle of a build. This container's scope is part of
/// that build and must not be marked in it.
class _SamplePage extends PageRoute<void>
    with MaterialRouteTransitionMixin<void> {
  _SamplePage({required this.builder});

  final WidgetBuilder builder;

  @override
  Widget buildContent(BuildContext context) => builder(context);

  @override
  bool get maintainState => true;

  @override
  bool get opaque => false;
}

/// The line over everything: that this is not real, the two ways on, and the
/// way back.
class _SampleLine extends StatelessWidget {
  const _SampleLine({required this.exits});

  final SampleChatsExits exits;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.colors;
    final style = TextButton.styleFrom(
      foregroundColor: colors.primary,
      minimumSize: const Size(0, kWeftMinTapTarget),
      padding: const EdgeInsets.symmetric(horizontal: WeftSpace.sm),
      textStyle: context.text.labelLarge?.copyWith(fontWeight: FontWeight.w700),
    );
    final label = Text(
      l10n.sampleChatsLabel,
      style: context.text.labelLarge?.copyWith(color: colors.onSurfaceVariant),
    );
    final ways = [
      (Icons.person_add_alt_rounded, l10n.loginCreateAccount, exits.onCreate),
      (Icons.login_rounded, l10n.loginSignIn, exits.onSignIn),
    ];
    return Material(
      color: colors.surfaceContainerHigh,
      child: SafeArea(
        bottom: false,
        child: Padding(
          // Past the window's own buttons on a Mac.
          padding: EdgeInsetsDirectional.only(
            start: WeftAppBar.insetFor(context),
            end: WeftSpace.xs,
          ),
          child: Row(
            children: [
              IconButton(
                tooltip: l10n.sampleChatsLeave,
                color: colors.onSurfaceVariant,
                onPressed: exits.onLeave,
                icon: const Icon(Icons.close_rounded, size: 20),
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, room) =>
                      _wordsFit(context, room.maxWidth, style)
                      ? Wrap(
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            label,
                            Wrap(
                              children: [
                                for (final (_, words, go) in ways)
                                  TextButton(
                                    style: style,
                                    onPressed: go,
                                    child: Text(words),
                                  ),
                              ],
                            ),
                          ],
                        )
                      : Row(
                          children: [
                            Expanded(
                              child: Align(
                                alignment: AlignmentDirectional.centerStart,
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: label,
                                ),
                              ),
                            ),
                            for (final (icon, words, go) in ways)
                              IconButton(
                                tooltip: words,
                                color: colors.primary,
                                onPressed: go,
                                icon: Icon(icon),
                              ),
                          ],
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Whether the two ways on fit as words: in one row with the label, or at
  /// close to the usual text size in a second one below it. With larger text
  /// the line would take the screen from the chats it is about.
  bool _wordsFit(BuildContext context, double width, ButtonStyle style) {
    final l10n = context.l10n;
    final scaler = MediaQuery.textScalerOf(context);
    double wide(String text, TextStyle? style) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textScaler: scaler,
        textDirection: Directionality.of(context),
        maxLines: 1,
      )..layout();
      final width = painter.width;
      painter.dispose();
      return width;
    }

    final strong = style.textStyle?.resolve(const {});
    final buttons =
        wide(l10n.loginCreateAccount, strong) +
        wide(l10n.loginSignIn, strong) +
        4 * WeftSpace.sm;
    if (buttons + wide(l10n.sampleChatsLabel, context.text.labelLarge) <=
        width) {
      return true;
    }
    return buttons <= width && scaler.scale(1) <= 1.3;
  }
}

/// The chat list, arranged by the design in use, with only what works here.
class _SampleInbox extends ConsumerWidget {
  const _SampleInbox({
    required this.onOpen,
    required this.onOpenTodos,
    required this.onCreate,
    required this.beside,
  });

  final ValueChanged<String> onOpen;
  final VoidCallback onOpenTodos;
  final VoidCallback onCreate;

  /// The conversation shown beside the list, if one is.
  final ValueNotifier<String>? beside;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final chats = ref.watch(visibleChatsProvider);
    final layout = ref.watch(inboxLayoutProvider);
    void open(Chat chat) => onOpen(chat.id);
    Widget row(Chat chat, {String? selected}) => LiveChatTile(
      key: ValueKey(chat.id),
      chat: chat,
      selected: chat.id == selected,
      onTap: () => open(chat),
    );
    return Scaffold(
      body: CustomScrollView(
        slivers: layout.slivers(
          context,
          InboxParts(
            header: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const InboxGreetingCard(),
                _Door(
                  icon: Icons.checklist_rounded,
                  title: l10n.todoTitle,
                  count: ref
                      .watch(todoListProvider)
                      .where((t) => !t.done)
                      .length,
                  onTap: onOpenTodos,
                ),
              ],
            ),
            status: const SizedBox.shrink(),
            statusAfter: (before, {except = const {}}) => SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsetsDirectional.fromSTEB(
                WeftSpace.md,
                0,
                WeftSpace.md,
                WeftSpace.md,
              ),
              child: Row(children: before),
            ),
            statusMenu: (_, chat, _) => open(chat),
            filters: layout.rail
                ? const Padding(
                    padding: EdgeInsets.symmetric(vertical: WeftSpace.sm),
                    child: InboxNetworkChips(),
                  )
                : const SizedBox.shrink(),
            networks: const InboxNetworkChips(),
            archiveNote: const SizedBox.shrink(),
            requests: const SizedBox.shrink(),
            threads: const SizedBox.shrink(),
            companion: const SizedBox.shrink(),
            chats: chats,
            open: open,
            peek: open,
          ),
          [
            SliverList.list(
              children: [
                for (final chat in chats)
                  if (beside case final beside?)
                    ValueListenableBuilder(
                      valueListenable: beside,
                      builder: (_, id, _) => row(chat, selected: id),
                    )
                  else
                    row(chat),
                _WithAccount(onCreate: onCreate),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// A row that leads somewhere.
class _Door extends StatelessWidget {
  const _Door({
    required this.icon,
    required this.title,
    required this.onTap,
    this.count = 0,
  });

  final IconData icon;
  final String title;
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    type: MaterialType.transparency,
    child: ListTile(
      leading: Icon(icon, color: context.colors.primary),
      title: Text(title),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (count > 0)
            Text(
              NumberFormat.decimalPattern(
                Localizations.localeOf(context).toLanguageTag(),
              ).format(count),
              style: context.text.labelLarge,
            ),
          const Icon(Icons.chevron_right_rounded),
        ],
      ),
      onTap: onTap,
    ),
  );
}

/// What needs an account. A tap says so.
class _WithAccount extends StatelessWidget {
  const _WithAccount({required this.onCreate});

  final VoidCallback onCreate;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SafeArea(
      top: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(
              WeftSpace.lg,
              WeftSpace.xl,
              WeftSpace.lg,
              WeftSpace.xs,
            ),
            child: Semantics(
              header: true,
              child: Text(
                l10n.sampleChatsWithAccount,
                style: context.text.labelLarge?.copyWith(
                  color: context.colors.onSurfaceVariant,
                ),
              ),
            ),
          ),
          for (final (icon, title, body) in [
            (
              Icons.add_link_rounded,
              l10n.firstMessengersTitle,
              l10n.sampleChatsConnectBody,
            ),
            (
              Icons.call_outlined,
              l10n.sampleChatsCalls,
              l10n.sampleChatsCallsBody,
            ),
            (
              Icons.auto_awesome_outlined,
              l10n.sampleChatsAi,
              l10n.sampleChatsAiBody,
            ),
          ])
            _Door(
              icon: icon,
              title: title,
              onTap: () => unawaited(_say(context, title, body)),
            ),
          const SizedBox(height: WeftSpace.lg),
        ],
      ),
    );
  }

  Future<void> _say(BuildContext context, String title, String body) async {
    if (await _askForAccount(context, title, body)) onCreate();
  }
}

/// Says kindly what an account is needed for. True to create one.
Future<bool> _askForAccount(
  BuildContext context,
  String title,
  String body,
) async {
  return await showModalBottomSheet<bool>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (context) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsetsDirectional.fromSTEB(
              WeftSpace.xl,
              0,
              WeftSpace.xl,
              WeftSpace.lg,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(title, style: context.text.titleLarge),
                const SizedBox(height: WeftSpace.sm),
                Text(body, style: context.text.bodyLarge),
                const SizedBox(height: WeftSpace.xl),
                FilledButton(
                  onPressed: () => Navigator.of(context).pop(true),
                  child: Text(context.l10n.loginCreateAccount),
                ),
                TextButton(
                  onPressed: () => Navigator.of(context).pop(false),
                  child: Text(context.l10n.commonNotNow),
                ),
              ],
            ),
          ),
        ),
      ) ??
      false;
}

/// One invented conversation on the app's conversation screen.
class _SampleConversation extends ConsumerWidget {
  const _SampleConversation({
    super.key,
    required this.chatId,
    required this.repository,
    required this.view,
    required this.drafts,
  });

  final String chatId;
  final SampleChatRepository repository;
  final ChatTargetViewBuilder view;
  final Map<String, String> drafts;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final chat = ChatContent.find(ref.watch(chatsProvider).value, chatId)?.chat;
    if (chat == null) return const Scaffold();
    final merged = chat.networks.length > 1;
    return view(
      ChatTarget(
        id: chatId,
        name: chat.title,
        subtitle: chat.networks.map((n) => n.label).join(' · '),
        avatar: (size) => WeftAvatar(
          label: chat.title,
          size: size,
          networks: chat.networks,
          semanticsLabel: '',
        ),
        openHint: '',
        onOpen: null,
        messages: repository.messagesOf(chat),
        notice: merged
            ? Padding(
                padding: const EdgeInsets.all(WeftSpace.md),
                child: WeftNoticeCard(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: WeftSpace.sm),
                    child: Text(
                      l10n.sampleChatsMerged(
                        chat.title,
                        chat.networks.first.label,
                        chat.networks.last.label,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
              )
            : null,
        showNetworks: merged,
        isGroup: chat.isGroup,
        // A link would open the browser, and so leave the device.
        opensLinks: false,
        panelsInside: true,
        composerLabel: l10n.sampleChatsComposer,
        onSend: (text, {replyTo}) => unawaited(
          replyTo == null
              ? repository.send(chatId, text)
              : repository.sendReply(chatId, text, replyToEventId: replyTo),
        ),
        draft: drafts[chatId] ?? '',
        saveDraft: (text) => drafts[chatId] = text,
      ),
    );
  }
}
