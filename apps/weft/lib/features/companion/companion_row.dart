part of 'companion_chat_screen.dart';

/// How the chat list writes a time; its own, handed in by the list.
typedef CompanionRowTime =
    String? Function(
      DateTime? at, {
      required DateTime now,
      required String justNow,
    });

/// The companion's row above the conversations, while it is kept there.
class CompanionEntry extends ConsumerWidget {
  const CompanionEntry({super.key, required this.time});

  final CompanionRowTime time;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      ref.watch(companionAtTopProvider)
      ? CompanionRow(time: time)
      : const SizedBox.shrink();
}

/// The companion's row in the chat list: the row of any chat, with what the
/// companion's conversation says in it.
///
/// Holding it, a right click, or the menu key with the row focused opens its
/// menu. A screen reader has the same verbs as actions.
class CompanionRow extends ConsumerStatefulWidget {
  const CompanionRow({super.key, required this.time});

  final CompanionRowTime time;

  @override
  ConsumerState<CompanionRow> createState() => _CompanionRowState();
}

class _CompanionRowState extends ConsumerState<CompanionRow> {
  /// Where the row was last pressed, for the menu a hold opens there.
  Offset? _pressed;

  /// What the row's preview line describes. Never marked as the user's own:
  /// nobody tracks a delivery here, and the chat shows no ticks either.
  WeftMessage? _last(AppL10n l10n, CompanionMessage? last) => last == null
      ? null
      : WeftMessage(
          eventId: last.id,
          roomId: kCompanionTargetId,
          network: ChatNetwork.unknown,
          senderId: kCompanionTargetId,
          senderName: '',
          timestamp: last.at.toLocal(),
          kind: MessageKind.text,
          isOwn: false,
          body: last.kind == CompanionMessageKind.crisisResources
              ? l10n.companionCrisisTitle
              : last.setting != null
              ? _settingPreview(l10n, last.setting!)
              : last.card != null
              ? outgoingCardTitle(l10n, last.card!)
              : last.text.replaceAll(RegExp(r'\s+'), ' '),
          replyToEventId: last.replyTo,
        );

  /// What the change is about; its setting alone would read like a message.
  String _settingPreview(AppL10n l10n, String id) {
    final change = ref
        .read(settingChangesProvider)
        .where((c) => c.id == id)
        .firstOrNull;
    return change == null
        ? l10n.companionToolChangeSetting
        : settingChangeTitle(l10n, change);
  }

  void _hide() {
    final l10n = context.l10n;
    final container = ProviderScope.containerOf(context, listen: false);
    ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
    showWeftMessage(
      context,
      l10n.companionHiddenMessage(l10n.companionTitle),
      action: SnackBarAction(
        label: l10n.snoozeUndo,
        onPressed: () => setCompanionHidden(container, hidden: false),
      ),
      // Long enough to read; the settings have the way back for good.
      duration: const Duration(seconds: 8),
      persist: false,
    );
    setCompanionHidden(container, hidden: true);
  }

  /// The row's verbs, in the menu's order. None of them deletes anything.
  List<({String id, IconData icon, String label, VoidCallback run})> _verbs(
    BuildContext context,
  ) {
    final l10n = context.l10n;
    final onTop = ref.read(companionKeptOnTopProvider);
    return [
      if (ref.read(companionStateProvider).unreadCount > 0)
        (
          id: 'read',
          icon: Icons.mark_email_read_outlined,
          label: l10n.inboxMarkRead,
          run: ref.read(companionServiceProvider).markRead,
        ),
      (
        id: 'top',
        icon: onTop ? Icons.push_pin_outlined : Icons.push_pin_rounded,
        label: onTop ? l10n.companionMenuNotOnTop : l10n.companionKeepOnTop,
        run: () => setCompanionKeptOnTop(
          ProviderScope.containerOf(context, listen: false),
          kept: !onTop,
        ),
      ),
      (
        id: 'hide',
        icon: Icons.visibility_off_outlined,
        label: l10n.companionMenuHide,
        run: _hide,
      ),
      (
        id: 'settings',
        icon: Icons.tune_rounded,
        label: l10n.companionMenuAiSettings,
        run: () => unawaited(
          Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const CompanionScreen()),
          ),
        ),
      ),
    ];
  }

  Future<void> _menu([Offset? at]) async {
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final row = context.findRenderObject()! as RenderBox;
    final position = at ?? row.localToGlobal(row.size.center(Offset.zero));
    final verbs = _verbs(context);
    final chosen = await showMenu<VoidCallback>(
      context: context,
      position: RelativeRect.fromRect(
        overlay.globalToLocal(position) & Size.zero,
        Offset.zero & overlay.size,
      ),
      items: [
        for (final verb in verbs)
          PopupMenuItem(
            key: ValueKey('companion-menu-${verb.id}'),
            value: verb.run,
            // A finger needs more room than a pointer.
            height: context.hasPointer
                ? MacMetrics.menuItemHeight
                : kMinInteractiveDimension,
            child: Row(
              children: [
                Icon(verb.icon, size: context.hasPointer ? 16 : 20),
                const SizedBox(width: WeftSpace.sm),
                Flexible(child: Text(verb.label)),
              ],
            ),
          ),
      ],
    );
    if (mounted) chosen?.call();
  }

  @override
  Widget build(BuildContext context) {
    // Rewrites the time when the device's 12/24-hour setting changes.
    MediaQuery.alwaysUse24HourFormatOf(context);
    final l10n = context.l10n;
    final state = ref.watch(companionStateProvider);
    final name = state.settings.nameOr(l10n.companionDefaultName);
    final last = _last(l10n, state.conversation.lastOrNull);
    final now = ref.watch(clockProvider);
    // Asked again on the same heartbeat as the other rows'.
    final time = ref.watch(
      chatsProvider.select(
        (_) => widget.time(
          last?.timestamp,
          now: now(),
          justNow: l10n.inboxTimeNow,
        ),
      ),
    );
    // Read again by [_verbs].
    final onTop = ref.watch(companionKeptOnTopProvider);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.contextMenu): _menu,
        const SingleActivator(LogicalKeyboardKey.f10, shift: true): _menu,
        // The Mac's, which has no menu key.
        const SingleActivator(LogicalKeyboardKey.enter, control: true): _menu,
      },
      child: Listener(
        onPointerDown: (event) => _pressed = event.position,
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          // Silent to a screen reader, as around every row of the list.
          excludeFromSemantics: true,
          onSecondaryTapUp: context.hasPointer
              ? (details) => unawaited(_menu(details.globalPosition))
              : null,
          child: ChatTile(
            chat: Chat(
              id: kCompanionTargetId,
              title: name,
              sources: const [],
              lastMessage: last,
              unreadCount: state.unreadCount,
              pinned: onTop,
            ),
            leading: CompanionAvatar(
              name: name,
              size: context.isMac ? 32 : context.design.chatRow.avatarSize,
            ),
            semanticsName: l10n.companionAvatarSemantics(name),
            typing: state.thinking,
            draft: state.draft,
            timeLabel: time,
            onTap: () => openCompanionChat(context),
            onLongPress: () => unawaited(_menu(_pressed)),
            onLongPressHint: l10n.chatShowActionsHint,
            customSemanticsActions: {
              for (final verb in _verbs(context))
                CustomSemanticsAction(label: verb.label): verb.run,
            },
          ),
        ),
      ),
    );
  }
}
