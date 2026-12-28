import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import '../app/localisation.dart';

import '../features/bridges/bridges_screen.dart';
import '../features/inbox/new_chat_sheet.dart';
import '../features/merge/merge_screen.dart';
import '../features/search/search_screen.dart';
import '../features/settings/settings_screen.dart';
import '../features/settings/shortcuts_sheet.dart';
import 'providers.dart';
import 'sample_chats.dart' show sampleChatsHandleProvider;
import 'shortcuts.dart';

/// Whether the desktop shell is showing its source list.
///
/// A provider rather than the shell's own state, because the menu bar is above
/// the shell and View ▸ Hide Sidebar has to reach it. It is also the only
/// window state a menu owns, which is why there is one of these and not a
/// window-state object.
class MacSidebarVisible extends Notifier<bool> {
  @override
  bool build() => true;

  void toggle() => state = !state;
}

final macSidebarVisibleProvider = NotifierProvider<MacSidebarVisible, bool>(
  MacSidebarVisible.new,
);

/// Sennit's menu bar.
///
/// A Mac app without one is not a Mac app: the menu bar is where the system
/// expects to find every verb, where a user goes to *discover* a keyboard
/// shortcut, and what makes the app scriptable and searchable through Help.
/// Its absence is as loud as a floating action button.
///
/// A pass-through on every other surface — [PlatformMenuBar] renders nothing
/// off macOS, and building the menus there would be dead weight in the tree.
///
/// The items dispatch through the same intents the keyboard does, resolved
/// against the navigator's context. That is deliberate: a menu item that
/// duplicated the shortcut's work would be a second implementation of it, and
/// the two would drift the first time either changed.
class WeftMenuBar extends ConsumerWidget {
  const WeftMenuBar({
    super.key,
    required this.navigatorKey,
    required this.child,
  });

  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;

  BuildContext? get _context => navigatorKey.currentContext;

  void _push(WidgetRef ref, Widget screen) => _withAccount(ref, () {
    navigatorKey.currentState?.push(
      MaterialPageRoute<void>(builder: (_) => screen),
    );
  });

  /// Runs [action], which is about the real app. Over the sample chats it says
  /// instead that an account is needed.
  void _withAccount(WidgetRef ref, VoidCallback action) {
    final samples = ref.read(sampleChatsHandleProvider);
    samples.isOpen ? samples.explain() : action();
  }

  /// Runs [intent] the way the shortcut for it would.
  void _invoke(WidgetRef ref, Intent intent) => _withAccount(ref, () {
    final context = _context;
    if (context == null) return;
    Actions.maybeInvoke(context, intent);
  });

  /// Runs a text-editing intent against whatever holds the caret.
  ///
  /// The focused field, not the navigator: Copy means copy *this* selection,
  /// and the actions that implement it are registered by `EditableText` at the
  /// focus, not by anything above it.
  void _editing(Intent intent) {
    final context = primaryFocus?.context;
    if (context == null) return;
    Actions.maybeInvoke(context, intent);
  }

  /// Edit ▸ Copy, which means two different things and has to try both.
  ///
  /// In a conversation the answer is [CopyMessageIntent] — copy the selection
  /// across the thread, or the focused bubble if there is none. Everywhere else
  /// — the composer, a search field, a settings text box — it is the
  /// framework's own copy against the caret. The chat's intent is asked for
  /// first and only handled if something in the tree above the focus actually
  /// registered it, so a caret in the composer falls straight through to the
  /// second case.
  ///
  /// `Actions.maybeInvoke` cannot tell "nobody handled it" from "handled, and
  /// the action returns void", so the action is looked up and its enabled state
  /// read before invoking rather than after.
  void _copy() {
    final context = primaryFocus?.context;
    if (context == null) return;
    const intent = CopyMessageIntent();
    final action = Actions.maybeFind<CopyMessageIntent>(
      context,
      intent: intent,
    );
    if (action != null && action.isEnabled(intent)) {
      Actions.of(context).invokeAction(action, intent, context);
      return;
    }
    _editing(CopySelectionTextIntent.copy);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!context.isMac) return child;

    final l10n = context.l10n;
    return PlatformMenuBar(
      menus: [
        PlatformMenu(
          // The application menu, whatever it is labelled — macOS replaces the
          // label with the app's name and always draws it first.
          // l10n-ignore: macOS replaces this with the app's own name.
          label: 'Sennit',
          menus: [
            const PlatformProvidedMenuItem(
              type: PlatformProvidedMenuItemType.about,
            ),
            PlatformMenuItemGroup(
              members: [
                PlatformMenuItem(
                  label: l10n.menuSettings,
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.comma,
                    meta: true,
                  ),
                  onSelected: () => _push(ref, const SettingsScreen()),
                ),
              ],
            ),
            const PlatformMenuItemGroup(
              members: [
                PlatformProvidedMenuItem(
                  type: PlatformProvidedMenuItemType.servicesSubmenu,
                ),
              ],
            ),
            const PlatformMenuItemGroup(
              members: [
                PlatformProvidedMenuItem(
                  type: PlatformProvidedMenuItemType.hide,
                ),
                PlatformProvidedMenuItem(
                  type: PlatformProvidedMenuItemType.hideOtherApplications,
                ),
                PlatformProvidedMenuItem(
                  type: PlatformProvidedMenuItemType.showAllApplications,
                ),
              ],
            ),
            const PlatformMenuItemGroup(
              members: [
                PlatformProvidedMenuItem(
                  type: PlatformProvidedMenuItemType.quit,
                ),
              ],
            ),
          ],
        ),
        PlatformMenu(
          label: l10n.menuFile,
          menus: [
            PlatformMenuItem(
              label: l10n.menuNewConversation,
              shortcut: const SingleActivator(
                LogicalKeyboardKey.keyN,
                meta: true,
              ),
              onSelected: () => _withAccount(ref, () {
                final target = _context;
                if (target != null) {
                  showNewChatSheet(target, ref);
                }
              }),
            ),
            PlatformMenuItem(
              label: l10n.menuSearch,
              shortcut: const SingleActivator(
                LogicalKeyboardKey.keyF,
                meta: true,
              ),
              onSelected: () => _push(ref, const SearchScreen()),
            ),
          ],
        ),
        PlatformMenu(
          label: l10n.menuEdit,
          menus: [
            PlatformMenuItemGroup(
              members: [
                PlatformMenuItem(
                  label: l10n.menuCut,
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.keyX,
                    meta: true,
                  ),
                  onSelected: () => _editing(
                    const CopySelectionTextIntent.cut(
                      SelectionChangedCause.keyboard,
                    ),
                  ),
                ),
                PlatformMenuItem(
                  label: l10n.menuCopy,
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.keyC,
                    meta: true,
                  ),
                  onSelected: _copy,
                ),
                PlatformMenuItem(
                  label: l10n.menuPaste,
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.keyV,
                    meta: true,
                  ),
                  onSelected: () => _editing(
                    const PasteTextIntent(SelectionChangedCause.keyboard),
                  ),
                ),
                PlatformMenuItem(
                  label: l10n.menuSelectAll,
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.keyA,
                    meta: true,
                  ),
                  onSelected: () => _editing(
                    const SelectAllTextIntent(SelectionChangedCause.keyboard),
                  ),
                ),
              ],
            ),
          ],
        ),
        PlatformMenu(
          label: l10n.menuView,
          menus: [
            PlatformMenuItem(
              label: ref.watch(macSidebarVisibleProvider)
                  ? l10n.menuHideSidebar
                  : l10n.menuShowSidebar,
              shortcut: const SingleActivator(
                LogicalKeyboardKey.keyS,
                meta: true,
                control: true,
              ),
              onSelected: () => _withAccount(
                ref,
                ref.read(macSidebarVisibleProvider.notifier).toggle,
              ),
            ),
            PlatformMenuItemGroup(
              members: [
                PlatformMenuItem(
                  label: ref.watch(showArchivedProvider)
                      ? l10n.menuShowActive
                      : l10n.menuShowArchived,
                  onSelected: () => _withAccount(
                    ref,
                    ref.read(showArchivedProvider.notifier).toggle,
                  ),
                ),
              ],
            ),
            const PlatformMenuItemGroup(
              members: [
                PlatformProvidedMenuItem(
                  type: PlatformProvidedMenuItemType.toggleFullScreen,
                ),
              ],
            ),
          ],
        ),
        PlatformMenu(
          label: l10n.menuConversation,
          menus: [
            PlatformMenuItemGroup(
              members: [
                PlatformMenuItem(
                  label: l10n.menuNextConversation,
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.arrowDown,
                    alt: true,
                  ),
                  onSelected: () => _invoke(ref, const NextChatIntent()),
                ),
                PlatformMenuItem(
                  label: l10n.menuPreviousConversation,
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.arrowUp,
                    alt: true,
                  ),
                  onSelected: () => _invoke(ref, const PreviousChatIntent()),
                ),
                PlatformMenuItem(
                  label: l10n.shortcutNextUnreadChat,
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.arrowDown,
                    alt: true,
                    shift: true,
                  ),
                  onSelected: () => _invoke(ref, const NextUnreadChatIntent()),
                ),
                PlatformMenuItem(
                  label: l10n.shortcutPreviousUnreadChat,
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.arrowUp,
                    alt: true,
                    shift: true,
                  ),
                  onSelected: () =>
                      _invoke(ref, const PreviousUnreadChatIntent()),
                ),
              ],
            ),
            PlatformMenuItemGroup(
              members: [
                PlatformMenuItem(
                  label: l10n.inboxMarkUnread,
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.keyU,
                    meta: true,
                    shift: true,
                  ),
                  onSelected: () => _invoke(ref, const MarkChatUnreadIntent()),
                ),
                PlatformMenuItem(
                  label: l10n.menuMarkAllRead,
                  onSelected: () => _invoke(ref, const MarkAllReadIntent()),
                ),
                PlatformMenuItem(
                  label: l10n.menuMergedChats,
                  onSelected: () => _push(ref, const MergeScreen()),
                ),
                PlatformMenuItem(
                  label: l10n.menuBridges,
                  onSelected: () => _push(ref, const BridgesScreen()),
                ),
              ],
            ),
          ],
        ),
        PlatformMenu(
          label: l10n.menuWindow,
          menus: const [
            PlatformProvidedMenuItem(
              type: PlatformProvidedMenuItemType.minimizeWindow,
            ),
            PlatformProvidedMenuItem(
              type: PlatformProvidedMenuItemType.zoomWindow,
            ),
            PlatformMenuItemGroup(
              members: [
                PlatformProvidedMenuItem(
                  type: PlatformProvidedMenuItemType.arrangeWindowsInFront,
                ),
              ],
            ),
          ],
        ),
        PlatformMenu(
          label: l10n.menuHelp,
          menus: [
            PlatformMenuItem(
              label: l10n.menuKeyboardShortcuts,
              shortcut: const SingleActivator(
                LogicalKeyboardKey.slash,
                meta: true,
              ),
              onSelected: () => _withAccount(ref, () {
                final target = _context;
                if (target != null) showShortcutsSheet(target);
              }),
            ),
          ],
        ),
      ],
      child: child,
    );
  }
}
