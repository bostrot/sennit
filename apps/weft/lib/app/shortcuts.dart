/// Weft's keyboard model.
///
/// The audit's CROSS-3 finding had two halves. The first — that whole surfaces
/// were unreachable by Tab — is answered by `WeftFocusable` in `weft_design`,
/// at each control. This file is the second: there were no shortcuts at all,
/// and the one key that did do something did the wrong thing, because Enter
/// sent a message and nothing put a line break into a five-line composer.
///
/// Three rules the bindings below are built to:
///
///  * **Nothing unmodified is claimed globally.** Every app-wide binding
///    carries Ctrl/Cmd or Alt, so no shortcut can swallow a character while the
///    composer has focus. The two unmodified keys Weft does use — Enter and
///    Escape — are bound *inside* the chat, where they mean something, and both
///    fall through when they do not: Escape is inert unless the composer is in
///    reply or edit mode, so it still closes the dialog above it.
///  * **The table is the documentation.** [weftKeyBindings] is what builds the
///    [Shortcuts] map *and* what the shortcuts sheet renders, so a binding
///    cannot be added without appearing in the sheet, and the sheet cannot
///    describe a key that does nothing.
///  * **A shortcut that cannot work is disabled, not silent.** Next/previous
///    conversation moves the selection in the detail pane, which a one-pane
///    window does not have — so on a narrow window the action reports itself
///    disabled and the key event carries on to whoever else wants it, rather
///    than being consumed by something the user cannot see happening.
library;

import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:weft_domain/weft_domain.dart';

import '../features/chat/composer_formatting.dart';
import '../features/inbox/new_chat_sheet.dart';
import '../features/search/search_screen.dart';
import '../features/settings/settings_screen.dart';
import '../features/settings/shortcuts_sheet.dart';
import 'companion_providers.dart' show companionServiceProvider;
import 'companion_row.dart';
import 'localisation.dart';
import 'providers.dart';
import 'tip_providers.dart' show tipSignsProvider;

/// Width at which the inbox and the open conversation sit side by side.
///
/// Public because the shortcuts have to ask the same question the layout does:
/// "next conversation" moves the selection, and on a window with no detail
/// pane there is nothing for the selection to move *in*.
const double kTwoPaneBreakpoint = 900;

/// Open the conversation below the current one in the inbox.
class NextChatIntent extends Intent {
  const NextChatIntent();
}

/// Open the conversation above the current one in the inbox.
class PreviousChatIntent extends Intent {
  const PreviousChatIntent();
}

/// Put the caret in the open conversation's composer.
class FocusComposerIntent extends Intent {
  const FocusComposerIntent();
}

/// Open search, with the field focused.
class FocusSearchIntent extends Intent {
  const FocusSearchIntent();
}

/// Scroll the open conversation back down to its newest message.
class JumpToLatestIntent extends Intent {
  const JumpToLatestIntent();
}

/// Leave the screen on top: a conversation opened from search, a settings
/// page.
///
/// A pushed screen on a desktop has no system back gesture: the arrow in its
/// bar was the only way out, and on a Mac the window's own buttons sit next to
/// it. Only enabled while there is something to go back from, so on the shell
/// itself the key carries on to whoever else wants it.
class GoBackIntent extends Intent {
  const GoBackIntent();
}

/// Show the list of every binding in this file.
class ShowShortcutsIntent extends Intent {
  const ShowShortcutsIntent();
}

/// Leave reply or edit mode without sending.
///
/// Handled inside the conversation rather than app-wide: Escape belongs to
/// whatever is on top, and a dialog over a chat with a reply half-typed must
/// still close on the first press.
class CancelComposerContextIntent extends Intent {
  const CancelComposerContextIntent();
}

/// Send what is in the composer.
class SendComposerIntent extends Intent {
  const SendComposerIntent();
}

/// Break the line instead of sending it.
class InsertComposerNewlineIntent extends Intent {
  const InsertComposerNewlineIntent();
}

/// Open the next conversation with something unread in it.
class NextUnreadChatIntent extends Intent {
  const NextUnreadChatIntent();
}

/// Open the previous conversation with something unread in it.
class PreviousUnreadChatIntent extends Intent {
  const PreviousUnreadChatIntent();
}

/// Pick an entry of the network rail: 0 is "All", 1 the first network.
class ShowNetworkIntent extends Intent {
  const ShowNetworkIntent(this.index);

  final int index;
}

/// Start a new conversation.
class NewChatIntent extends Intent {
  const NewChatIntent();
}

/// Open settings.
class OpenSettingsIntent extends Intent {
  const OpenSettingsIntent();
}

/// Mark every conversation in the inbox read.
class MarkAllReadIntent extends Intent {
  const MarkAllReadIntent();
}

/// Mark the open conversation unread again.
class MarkChatUnreadIntent extends Intent {
  const MarkChatUnreadIntent();
}

/// Rewrite your own newest message — ↑ in an empty composer.
class EditLastMessageIntent extends Intent {
  const EditLastMessageIntent();
}

/// Reply to the message the reader is on: the focused bubble, or the one
/// under the pointer.
class ReplyToMessageIntent extends Intent {
  const ReplyToMessageIntent();
}

/// Rewrite the message the reader is on, when it is theirs.
class EditMessageIntent extends Intent {
  const EditMessageIntent();
}

/// Delete the message the reader is on, when it is theirs. Always confirmed.
class DeleteMessageIntent extends Intent {
  const DeleteMessageIntent();
}

/// React to the message the reader is on, or to the newest one.
class ReactToMessageIntent extends Intent {
  const ReactToMessageIntent();
}

/// Scroll the open conversation by a screen; [older] is towards the past.
class ScrollConversationIntent extends Intent {
  const ScrollConversationIntent({required this.older});

  final bool older;
}

/// One row of the shortcuts sheet, and — when it has an [intent] — one entry in
/// the app-wide [Shortcuts] map.
///
/// A binding with no intent is one a screen owns for itself: Enter, Shift+Enter
/// and Escape are the composer's, and claiming them app-wide would take Enter
/// away from every button in the app. They are listed here anyway because a
/// shortcuts sheet that omits "how do I type a second line" is the sheet not
/// answering the question people actually have.
@immutable
class WeftKeyBinding {
  const WeftKeyBinding({
    required this.description,
    required this.activators,
    this.intent,
    this.intents,
    this.isRange = false,
  });

  final String description;

  /// Every key combination that does this, in the order the sheet lists them.
  final List<SingleActivator> activators;

  /// Null for a binding a screen installs itself.
  final Intent? intent;

  /// One intent per activator, for a binding whose keys each do a different
  /// one of the same thing — ⌘1 to ⌘9. Wins over [intent].
  final List<Intent>? intents;

  /// Whether the sheet shows [activators] as one span, "⌘ + 1–9", rather than
  /// as nine key caps.
  final bool isRange;

  /// The intent [activators]`[index]` sends in the app-wide map.
  Intent? intentAt(int index) => intents?[index] ?? intent;

  /// Whether this binding belongs in the app-wide map at all.
  bool get isAppWide => intent != null || intents != null;
}

/// Every binding Weft has, in the order the sheet shows them.
///
/// [useMetaKey] picks Cmd over Ctrl. Registering both would be simpler and is
/// wrong on macOS, where Ctrl+F moves the caret forward a character inside a
/// text field — a shortcut that stole it would break editing in the composer to
/// save one branch here.
///
/// [inBrowser] leaves out what a browser keeps for itself and never hands to a
/// page — Ctrl+N, Ctrl+1…9 and Ctrl+Page Up/Down are its windows and tabs,
/// and Shift+Esc is Chrome's task manager — so Sennit Web's sheet does not
/// promise a key that would open a tab instead.
///
/// [sendOnEnter] is the composer setting, so the sheet says what Return does
/// on this machine rather than what it does by default.
List<WeftKeyBinding> weftKeyBindings(
  AppL10n l10n, {
  bool? useMetaKey,
  bool? inBrowser,
  bool sendOnEnter = true,
}) {
  final meta = useMetaKey ?? _platformUsesMetaKey;
  final web = inBrowser ?? kIsWeb;
  SingleActivator primary(
    LogicalKeyboardKey key, {
    bool shift = false,
    bool alt = false,
  }) =>
      SingleActivator(key, control: !meta, meta: meta, shift: shift, alt: alt);

  const digits = [
    LogicalKeyboardKey.digit1,
    LogicalKeyboardKey.digit2,
    LogicalKeyboardKey.digit3,
    LogicalKeyboardKey.digit4,
    LogicalKeyboardKey.digit5,
    LogicalKeyboardKey.digit6,
    LogicalKeyboardKey.digit7,
    LogicalKeyboardKey.digit8,
    LogicalKeyboardKey.digit9,
  ];

  return [
    WeftKeyBinding(
      description: l10n.shortcutNextChat,
      activators: [
        const SingleActivator(LogicalKeyboardKey.arrowDown, alt: true),
        if (!web) primary(LogicalKeyboardKey.pageDown),
      ],
      intent: const NextChatIntent(),
    ),
    WeftKeyBinding(
      description: l10n.shortcutPreviousChat,
      activators: [
        const SingleActivator(LogicalKeyboardKey.arrowUp, alt: true),
        if (!web) primary(LogicalKeyboardKey.pageUp),
      ],
      intent: const PreviousChatIntent(),
    ),
    WeftKeyBinding(
      description: l10n.shortcutNextUnreadChat,
      activators: const [
        SingleActivator(LogicalKeyboardKey.arrowDown, alt: true, shift: true),
      ],
      intent: const NextUnreadChatIntent(),
    ),
    WeftKeyBinding(
      description: l10n.shortcutPreviousUnreadChat,
      activators: const [
        SingleActivator(LogicalKeyboardKey.arrowUp, alt: true, shift: true),
      ],
      intent: const PreviousUnreadChatIntent(),
    ),
    // ⌘1 is "All", the rail's first entry, and the networks follow in the
    // rail's own order — the folder keys of the desktop messengers that have
    // a sidebar like it.
    if (!web)
      WeftKeyBinding(
        description: l10n.shortcutShowNetwork,
        activators: [for (final key in digits) primary(key)],
        intents: [for (var i = 0; i < digits.length; i++) ShowNetworkIntent(i)],
        isRange: true,
      ),
    WeftKeyBinding(
      description: l10n.inboxSearchAll,
      activators: [
        primary(LogicalKeyboardKey.keyF),
        primary(LogicalKeyboardKey.keyK),
      ],
      intent: const FocusSearchIntent(),
    ),
    if (!web)
      WeftKeyBinding(
        description: l10n.inboxNewChatTooltip,
        activators: [primary(LogicalKeyboardKey.keyN)],
        intent: const NewChatIntent(),
      ),
    WeftKeyBinding(
      description: l10n.shortcutWriteMessage,
      activators: [primary(LogicalKeyboardKey.keyM, shift: true)],
      intent: const FocusComposerIntent(),
    ),
    WeftKeyBinding(
      description: l10n.inboxMarkUnread,
      activators: [primary(LogicalKeyboardKey.keyU, shift: true)],
      intent: const MarkChatUnreadIntent(),
    ),
    // Shift+Esc rather than a chord: it is what the team messengers use, it
    // types nothing, and a bare Escape stays with whatever is on top.
    if (!web)
      WeftKeyBinding(
        description: l10n.inboxMenuMarkAllRead,
        activators: const [
          SingleActivator(LogicalKeyboardKey.escape, shift: true),
        ],
        intent: const MarkAllReadIntent(),
      ),
    WeftKeyBinding(
      description: l10n.commonSettings,
      activators: [primary(LogicalKeyboardKey.comma)],
      intent: const OpenSettingsIntent(),
    ),
    // The chat's jump-to-latest button, from the keyboard. ⌘↓ on a Mac and
    // Ctrl+End elsewhere, because those are what "to the end" already means
    // there — and in a text field too, which is why the action stands aside
    // until the caret has nowhere further down to go.
    WeftKeyBinding(
      description: l10n.chatJumpToLatest,
      activators: [
        if (meta)
          const SingleActivator(LogicalKeyboardKey.arrowDown, meta: true)
        else
          const SingleActivator(LogicalKeyboardKey.end, control: true),
      ],
      intent: const JumpToLatestIntent(),
    ),
    WeftKeyBinding(
      description: l10n.shortcutsTitle,
      activators: [primary(LogicalKeyboardKey.slash)],
      intent: const ShowShortcutsIntent(),
    ),
    // ⌘[ is a Mac's "back" in every app with a history; Alt+← is the same
    // everywhere else.
    WeftKeyBinding(
      description: l10n.commonBack,
      activators: [
        if (meta)
          const SingleActivator(LogicalKeyboardKey.bracketLeft, meta: true)
        else
          const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true),
      ],
      intent: const GoBackIntent(),
    ),
    // The composer's. Documented here, bound there — see the library comment
    // above for why they are not in the app-wide map. The chord sends under
    // either setting, so it is listed under either: someone who learned it
    // with Return breaking the line should not think it stopped working.
    WeftKeyBinding(
      description: l10n.shortcutSend,
      activators: [
        if (sendOnEnter) const SingleActivator(LogicalKeyboardKey.enter),
        primary(LogicalKeyboardKey.enter),
      ],
    ),
    WeftKeyBinding(
      description: l10n.shortcutNewLine,
      activators: [
        if (!sendOnEnter) const SingleActivator(LogicalKeyboardKey.enter),
        const SingleActivator(LogicalKeyboardKey.enter, shift: true),
      ],
    ),
    WeftKeyBinding(
      description: l10n.shortcutCancelReply,
      activators: const [SingleActivator(LogicalKeyboardKey.escape)],
    ),
    WeftKeyBinding(
      description: l10n.shortcutEditLastMessage,
      activators: const [SingleActivator(LogicalKeyboardKey.arrowUp)],
    ),
    for (final format in ComposerFormat.values)
      WeftKeyBinding(
        description: format.label(l10n),
        activators: [_formatActivator(format, meta)],
      ),
    // The conversation's. Bare letters, which is safe only because they are
    // bound around the message list and never around the composer: with the
    // caret in the field, R is an R.
    WeftKeyBinding(
      description: l10n.shortcutReplyToMessage,
      activators: const [SingleActivator(LogicalKeyboardKey.keyR)],
    ),
    WeftKeyBinding(
      description: l10n.shortcutEditMessage,
      activators: const [SingleActivator(LogicalKeyboardKey.keyE)],
    ),
    WeftKeyBinding(
      description: l10n.shortcutDeleteMessage,
      activators: const [
        SingleActivator(LogicalKeyboardKey.delete),
        SingleActivator(LogicalKeyboardKey.backspace),
      ],
    ),
    WeftKeyBinding(
      description: l10n.shortcutReactToMessage,
      activators: [primary(LogicalKeyboardKey.backslash, shift: true)],
    ),
    WeftKeyBinding(
      description: l10n.shortcutScrollConversation,
      activators: const [
        SingleActivator(LogicalKeyboardKey.pageUp),
        SingleActivator(LogicalKeyboardKey.pageDown),
      ],
    ),
  ];
}

/// The app-wide map: every binding in [weftKeyBindings] that carries an intent.
///
/// Built from the same list rather than a second table of its own, which is
/// what stops a shortcut being documented in the sheet and bound to nothing.
/// The locale is [weftPlatformL10n] rather than the app's resolved one because
/// this map reads only activators and intents — the descriptions it walks past
/// never reach a screen, so which language they were built in cannot matter.
Map<ShortcutActivator, Intent> weftShortcutMap({
  bool? useMetaKey,
  bool? inBrowser,
}) {
  return {
    for (final binding in weftKeyBindings(
      weftPlatformL10n(),
      useMetaKey: useMetaKey,
      inBrowser: inBrowser,
    ))
      if (binding.isAppWide)
        for (var i = 0; i < binding.activators.length; i++)
          binding.activators[i]: binding.intentAt(i)!,
  };
}

/// The keys a conversation's message list answers to: the focused bubble's,
/// or — with the focus in the list — the one under the pointer.
///
/// Delete *and* Backspace, because the key a Mac labels "delete" is the one
/// that sends Backspace.
const Map<ShortcutActivator, Intent> messageKeyShortcuts = {
  SingleActivator(LogicalKeyboardKey.keyR): ReplyToMessageIntent(),
  SingleActivator(LogicalKeyboardKey.keyE): EditMessageIntent(),
  SingleActivator(LogicalKeyboardKey.delete): DeleteMessageIntent(),
  SingleActivator(LogicalKeyboardKey.backspace): DeleteMessageIntent(),
};

/// The actions behind [messageKeyShortcuts]: a bubble's own, or the
/// conversation's for the bubble under the pointer.
///
/// Each is disabled while the caret is in a text field, which is what lets
/// bare letters be shortcuts at all — a field inside the list, a poll option
/// or a caption, still gets its R — and disabled where its verb is null, so
/// the key carries on to the next handler out.
Map<Type, Action<Intent>> messageKeyActions({
  VoidCallback? reply,
  VoidCallback? edit,
  VoidCallback? delete,
  VoidCallback? react,
  bool Function()? replyEnabled,
  bool Function()? editEnabled,
  bool Function()? deleteEnabled,
}) {
  bool can(VoidCallback? verb, bool Function()? enabled) =>
      verb != null && (enabled?.call() ?? true) && !focusIsInTextField();
  return {
    ReplyToMessageIntent: WeftGuardedAction<ReplyToMessageIntent>(
      onInvoke: () => reply!(),
      enabled: () => can(reply, replyEnabled),
    ),
    EditMessageIntent: WeftGuardedAction<EditMessageIntent>(
      onInvoke: () => edit!(),
      enabled: () => can(edit, editEnabled),
    ),
    DeleteMessageIntent: WeftGuardedAction<DeleteMessageIntent>(
      onInvoke: () => delete!(),
      enabled: () => can(delete, deleteEnabled),
    ),
    // Not muted by a text field: it carries ⌘/Ctrl and Shift, so it types
    // nothing, and reacting from the composer is the point of it.
    ReactToMessageIntent: WeftGuardedAction<ReactToMessageIntent>(
      onInvoke: () => react!(),
      enabled: () => react != null,
    ),
  };
}

/// Whether the caret is in a text field.
bool focusIsInTextField() =>
    FocusManager.instance.primaryFocus?.context
        ?.findAncestorStateOfType<EditableTextState>() !=
    null;

/// The keys the whole conversation answers to, composer included.
///
/// Page Up and Page Down scroll the thread even with the caret in the
/// composer, which has at most five lines to page through; with Shift they are
/// still the field's, for selecting.
Map<ShortcutActivator, Intent> conversationShortcuts({bool? useMetaKey}) {
  final meta = useMetaKey ?? _platformUsesMetaKey;
  return {
    const SingleActivator(LogicalKeyboardKey.pageUp):
        const ScrollConversationIntent(older: true),
    const SingleActivator(LogicalKeyboardKey.pageDown):
        const ScrollConversationIntent(older: false),
    SingleActivator(
      LogicalKeyboardKey.backslash,
      shift: true,
      control: !meta,
      meta: meta,
    ): const ReactToMessageIntent(),
  };
}

/// Paste into the composer, whatever is on the clipboard.
///
/// A separate intent from the framework's `PasteTextIntent` because the
/// question it answers is different: a clipboard holding a screenshot should
/// attach a picture, and one holding text should paste text. The action decides
/// which, and hands the second case straight back to the framework.
class PasteIntoComposerIntent extends Intent {
  const PasteIntoComposerIntent();
}

/// Copy what the reader is pointing at in a conversation.
///
/// One intent for two things, because to the person pressing the key they are
/// one thing. With text selected across the thread it copies the selection;
/// with nothing selected and a bubble focused it copies that message — the
/// behaviour "Copy" in the actions sheet has always had.
///
/// A separate intent from the framework's [CopySelectionTextIntent] rather than
/// an override of it, and this is the whole reason: a message bubble is not an
/// `EditableText`, `SelectableRegion`'s copy action knows only about the
/// selection, and neither can answer "copy the message under the caret". The
/// chat registers this one and decides; everything above it — the Mac menu bar,
/// the Ctrl+C binding on Windows and Linux — just sends it.
class CopyMessageIntent extends Intent {
  const CopyMessageIntent();
}

/// Copy, in a conversation, on a platform with no menu bar to claim it.
///
/// macOS never gets here: `PlatformMenuBar` hands ⌘C to AppKit, which invokes
/// the Edit menu item directly and the key event never reaches the focus tree.
/// Windows and Linux have no menu bar, so the binding has to live in the
/// widget tree — installed *around the message list only*, so a composer with
/// the caret in it keeps the framework's own copy.
const Map<ShortcutActivator, Intent> messageCopyShortcuts = {
  SingleActivator(LogicalKeyboardKey.keyC, meta: true): CopyMessageIntent(),
  SingleActivator(LogicalKeyboardKey.keyC, control: true): CopyMessageIntent(),
};

/// The composer's shortcuts, installed around the field itself.
///
/// Around the field and not app-wide, and this is the whole reason KEY-04 was a
/// bug rather than an oversight: `textInputAction: TextInputAction.send` hands
/// Enter to the platform's text input, which calls `performAction` and inserts
/// nothing — so a five-line composer had no way to reach line two. Handling the
/// key here means the framework marks it handled and the embedder never
/// forwards it, which is what lets Shift+Enter mean something different from
/// Enter. A soft keyboard sends no key events at all and still goes through
/// `onSubmitted`, so a phone is unaffected either way.
/// Asks the composer to apply a [ComposerFormat] to its selection.
class FormatComposerIntent extends Intent {
  const FormatComposerIntent(this.format);

  final ComposerFormat format;
}

/// The keys for the composer's formats: ⌘ on Apple platforms, Ctrl
/// elsewhere. Only the one modifier per platform, unlike paste: Ctrl+B and
/// Ctrl+E move the caret in a Mac text field and must keep doing so.
Map<ShortcutActivator, Intent> composerFormatShortcuts({bool? useMetaKey}) => {
  for (final format in ComposerFormat.values)
    _formatActivator(format, useMetaKey ?? _platformUsesMetaKey):
        FormatComposerIntent(format),
};

SingleActivator _formatActivator(ComposerFormat format, bool meta) =>
    SingleActivator(
      format.key,
      meta: meta,
      control: !meta,
      shift: format.shift,
    );

/// [composerShortcutsFor] with Return bound to sending, which is what it was
/// before the behaviour became a setting.
const Map<ShortcutActivator, Intent> composerShortcuts = {
  SingleActivator(LogicalKeyboardKey.enter): SendComposerIntent(),
  SingleActivator(LogicalKeyboardKey.numpadEnter): SendComposerIntent(),
  SingleActivator(LogicalKeyboardKey.enter, shift: true):
      InsertComposerNewlineIntent(),
  SingleActivator(LogicalKeyboardKey.numpadEnter, shift: true):
      InsertComposerNewlineIntent(),
  // Both modifiers, unconditionally: ⌘V is paste on a Mac and Ctrl+V on
  // Windows and Linux, and neither combination means anything else in a text
  // field on the platform that does not use it.
  SingleActivator(LogicalKeyboardKey.keyV, meta: true):
      PasteIntoComposerIntent(),
  SingleActivator(LogicalKeyboardKey.keyV, control: true):
      PasteIntoComposerIntent(),
};

/// [composerShortcuts] in a browser, where paste is the browser's own.
///
/// Sennit Web cannot ask for the clipboard: over the phone's plain-http link
/// the clipboard API is not there at all, and over the relay reading it asks
/// for a permission. Binding ⌘V/Ctrl+V here marked the key handled, so the
/// browser never pasted either, and the composer took nothing. Left unbound,
/// the key reaches the browser's text field, which pastes the way any page
/// does. Images are not lost by this: Sennit Web sends no attachments.
final Map<ShortcutActivator, Intent> browserComposerShortcuts = {
  for (final MapEntry(:key, :value) in composerShortcuts.entries)
    if (value is! PasteIntoComposerIntent) key: value,
};

/// The composer's keys, given what Return is set to do.
///
/// Both arrangements bind the same two intents; which key carries which is the
/// whole of the setting. The modifier chord sends in both, because a person who
/// has turned Return into a newline still needs a way to send that does not
/// involve reaching for the mouse — and Cmd+Return is what every editor with
/// this setting uses.
Map<ShortcutActivator, Intent> composerShortcutsFor({
  required bool sendOnEnter,
}) => {
  // Only ever enabled with the field empty and nothing being replied to, so
  // in a draft ↑ still moves the caret up a line.
  const SingleActivator(LogicalKeyboardKey.arrowUp):
      const EditLastMessageIntent(),
  const SingleActivator(LogicalKeyboardKey.enter, meta: true):
      const SendComposerIntent(),
  const SingleActivator(LogicalKeyboardKey.enter, control: true):
      const SendComposerIntent(),
  const SingleActivator(LogicalKeyboardKey.numpadEnter, meta: true):
      const SendComposerIntent(),
  const SingleActivator(LogicalKeyboardKey.numpadEnter, control: true):
      const SendComposerIntent(),
  if (sendOnEnter) ...{
    const SingleActivator(LogicalKeyboardKey.enter): const SendComposerIntent(),
    const SingleActivator(LogicalKeyboardKey.numpadEnter):
        const SendComposerIntent(),
    const SingleActivator(LogicalKeyboardKey.enter, shift: true):
        const InsertComposerNewlineIntent(),
    const SingleActivator(LogicalKeyboardKey.numpadEnter, shift: true):
        const InsertComposerNewlineIntent(),
  } else ...{
    const SingleActivator(LogicalKeyboardKey.enter):
        const InsertComposerNewlineIntent(),
    const SingleActivator(LogicalKeyboardKey.numpadEnter):
        const InsertComposerNewlineIntent(),
    const SingleActivator(LogicalKeyboardKey.enter, shift: true):
        const InsertComposerNewlineIntent(),
    const SingleActivator(LogicalKeyboardKey.numpadEnter, shift: true):
        const InsertComposerNewlineIntent(),
  },
  const SingleActivator(LogicalKeyboardKey.keyV, meta: true):
      const PasteIntoComposerIntent(),
  const SingleActivator(LogicalKeyboardKey.keyV, control: true):
      const PasteIntoComposerIntent(),
};

/// Left and Right for a text field whose words run right to left.
///
/// Flutter's text-editing keys are logical: Left is "one character back" and
/// Right is "one character on", whatever the paragraph's direction. In Arabic
/// or Hebrew back is to the *right*, so with the caret at the start of a line
/// Left did nothing and Right jumped the wrong way — and Shift+Left selected
/// away from the words the arrow pointed at. Every native text field moves the
/// caret the way the key points, and a hardware keyboard or a D-pad on a
/// phone set to Arabic is where this was met.
///
/// The same intents the framework binds on [platform], with the two keys
/// swapped. Up and Down need nothing: lines run top to bottom in every script.
Map<ShortcutActivator, Intent> rtlCaretShortcuts(TargetPlatform platform) {
  final apple =
      platform == TargetPlatform.macOS || platform == TargetPlatform.iOS;
  Map<ShortcutActivator, Intent> pair(
    Intent Function(bool forward) intent, {
    bool shift = false,
    bool alt = false,
    bool control = false,
    bool meta = false,
  }) => {
    // Left goes on, Right goes back.
    SingleActivator(
      LogicalKeyboardKey.arrowLeft,
      shift: shift,
      alt: alt,
      control: control,
      meta: meta,
    ): intent(
      true,
    ),
    SingleActivator(
      LogicalKeyboardKey.arrowRight,
      shift: shift,
      alt: alt,
      control: control,
      meta: meta,
    ): intent(
      false,
    ),
  };

  return {
    ...pair(
      (forward) => ExtendSelectionByCharacterIntent(
        forward: forward,
        collapseSelection: true,
      ),
    ),
    ...pair(
      (forward) => ExtendSelectionByCharacterIntent(
        forward: forward,
        collapseSelection: false,
      ),
      shift: true,
    ),
    if (apple) ...{
      ...pair(
        (forward) => ExtendSelectionToNextWordBoundaryIntent(
          forward: forward,
          collapseSelection: true,
        ),
        alt: true,
      ),
      ...pair(
        (forward) => ExtendSelectionToNextWordBoundaryOrCaretLocationIntent(
          forward: forward,
        ),
        shift: true,
        alt: true,
      ),
      ...pair(
        (forward) => ExtendSelectionToLineBreakIntent(
          forward: forward,
          collapseSelection: true,
        ),
        meta: true,
      ),
      ...pair(
        (forward) => ExpandSelectionToLineBreakIntent(forward: forward),
        shift: true,
        meta: true,
      ),
    } else ...{
      ...pair(
        (forward) => ExtendSelectionToNextWordBoundaryIntent(
          forward: forward,
          collapseSelection: true,
        ),
        control: true,
      ),
      ...pair(
        (forward) => ExtendSelectionToNextWordBoundaryIntent(
          forward: forward,
          collapseSelection: false,
        ),
        shift: true,
        control: true,
      ),
    },
  };
}

/// [composerShortcutsFor] in a browser — see [browserComposerShortcuts].
Map<ShortcutActivator, Intent> browserComposerShortcutsFor({
  required bool sendOnEnter,
}) => {
  for (final MapEntry(:key, :value) in composerShortcutsFor(
    sendOnEnter: sendOnEnter,
  ).entries)
    if (value is! PasteIntoComposerIntent) key: value,
};

/// [composerShortcutsFor] for a caption field: the same Return and
/// ⌘/Ctrl+Return, without the composer's ↑ and paste, which belong to the
/// conversation's composer and mean nothing in a caption.
Map<ShortcutActivator, Intent> captionShortcutsFor({
  required bool sendOnEnter,
}) => {
  for (final MapEntry(:key, :value) in composerShortcutsFor(
    sendOnEnter: sendOnEnter,
  ).entries)
    if (value is SendComposerIntent || value is InsertComposerNewlineIntent)
      key: value,
};

/// Whether the composer is typed into on an on-screen keyboard first — a phone
/// or tablet app, not a browser and not a desktop.
///
/// There the soft keyboard's Return follows its own setting ("Send with
/// Return"), because it sends no key events and so the hardware rules above
/// never see it.
bool get composerHasSoftKeyboard =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

/// What the on-screen keyboard's Return key is, given the setting.
///
/// On, the key shows a send glyph and fires the field's `onSubmitted`. Off, it
/// is a plain Return and the field is multi-line, so the key breaks the line
/// and the Send button sends. Where there is no soft keyboard to speak of the
/// composer keeps the send action it always had: a desktop sends no
/// `performAction` for Return, its key events go through [Shortcuts] first.
///
/// The field is multi-line either way (a five-line field's default keyboard),
/// so only the action changes.
TextInputAction composerSoftReturn({
  required bool sendWithReturn,
  bool? softKeyboard,
}) => (softKeyboard ?? composerHasSoftKeyboard) && !sendWithReturn
    ? TextInputAction.newline
    : TextInputAction.send;

/// The `sendOnEnter` the composer's [Shortcuts] get.
///
/// The hardware setting, except on Android while the on-screen keyboard is up:
/// some keyboards there (Samsung's, older Gboards) deliver their Return as a
/// key event rather than as text, and Flutter hands that event to the
/// framework before the field. Bound by the hardware setting it would send
/// where the soft keyboard is set to break the line, or the other way round —
/// so while that keyboard is on screen, Return follows its setting. A hardware
/// keyboard hides it, and then the hardware rules apply as ever.
bool composerReturnSends({
  required bool sendOnEnter,
  required bool sendWithReturn,
  required bool softKeyboardShown,
  TargetPlatform? platform,
}) =>
    !kIsWeb &&
        (platform ?? defaultTargetPlatform) == TargetPlatform.android &&
        softKeyboardShown
    ? sendWithReturn
    : sendOnEnter;

/// Builds [builder] with whether the on-screen keyboard is on screen.
///
/// Read from the view, not from [MediaQuery]: a [Scaffold] takes the
/// keyboard's inset out of the `MediaQuery` its body sees, so inside a chat it
/// is always zero. Rebuilt when the view's metrics change, which is when the
/// keyboard opens or closes.
class SoftKeyboardShownBuilder extends StatefulWidget {
  const SoftKeyboardShownBuilder({required this.builder, super.key});

  final Widget Function(BuildContext context, bool shown) builder;

  @override
  State<SoftKeyboardShownBuilder> createState() =>
      _SoftKeyboardShownBuilderState();
}

class _SoftKeyboardShownBuilderState extends State<SoftKeyboardShownBuilder>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, View.of(context).viewInsets.bottom > 0);
}

/// Replaces the selection in [controller] with a line break.
///
/// The composing region is cleared rather than carried over: on a platform with
/// an IME the range describes the text that was there before the edit, and
/// leaving it behind makes the next keystroke overwrite the newline that was
/// just inserted.
void insertComposerNewline(TextEditingController controller) {
  final value = controller.value;
  final selection = value.selection;
  if (!selection.isValid) {
    controller.value = TextEditingValue(
      // l10n-ignore: the user's own draft with a line break added.
      text: '${value.text}\n',
      selection: TextSelection.collapsed(offset: value.text.length + 1),
    );
    return;
  }
  controller.value = TextEditingValue(
    text: value.text.replaceRange(selection.start, selection.end, '\n'),
    selection: TextSelection.collapsed(offset: selection.start + 1),
  );
}

/// The open conversation's composer, for the shortcut that focuses it.
///
/// A registry rather than an [Actions] handler in the chat, because of where
/// the focus is when the shortcut is pressed: on a two-pane desktop the user is
/// in the inbox list, which is a *sibling* of the conversation, so no ancestor
/// of the focused widget can reach the composer's node. There is one open
/// conversation at a time either way — inline on a wide window, pushed on a
/// narrow one — and the last one to register is the one on screen.
class ComposerHandle {
  FocusNode? _node;
  Object? _owner;
  String? Function()? _chatId;

  /// Claims the handle for [owner]'s [node]. [chatId] names the conversation
  /// it writes into, for the shortcuts that act on "this chat" from outside it.
  void register(Object owner, FocusNode node, {String? Function()? chatId}) {
    _owner = owner;
    _node = node;
    _chatId = chatId;
  }

  /// Releases it, if [owner] still holds it.
  ///
  /// Guarded, because a route push builds the new conversation before the old
  /// one is disposed: unregistering unconditionally would clear the handle the
  /// incoming screen had just taken.
  void release(Object owner) {
    if (identical(_owner, owner)) {
      _owner = null;
      _node = null;
      _chatId = null;
    }
  }

  bool get isAvailable => _node?.canRequestFocus ?? false;

  /// Whether a conversation is open, a chat or not.
  bool get isRegistered => _owner != null;

  /// The open chat, or null when none is or the conversation is no chat.
  String? get chatId => _chatId?.call();

  /// Moves focus to the composer. False when there is no conversation open.
  bool focus() {
    final node = _node;
    if (node == null || !node.canRequestFocus) return false;
    node.requestFocus();
    return true;
  }
}

final composerHandleProvider = Provider<ComposerHandle>(
  (ref) => ComposerHandle(),
);

/// Text waiting to be put into a conversation's composer.
///
/// "Send a message to Anna saying I'm late" arrives as a link with the words
/// in it, and the conversation it names may not be on screen yet — on a cold
/// start it is seconds from existing. So the text is parked here under the
/// chat id and the conversation takes it when it opens, or at once if it is
/// already open. It is never sent from here: the user reads it and presses
/// send, which is the confirmation an App Action has no other way to ask for.
class ComposerPrefill extends ChangeNotifier {
  final Map<String, String> _pending = {};
  String? _answering;

  /// Has [chatId]'s conversation open with the composer focused, for an
  /// "Answer" button outside it.
  void answer(String chatId) {
    _answering = chatId;
    notifyListeners();
  }

  /// Whether that was asked for any of [chatIds]; true once.
  bool takeAnswer(Iterable<String> chatIds) {
    if (!chatIds.contains(_answering)) return false;
    _answering = null;
    return true;
  }

  /// Parks [text] for [chatId], replacing anything parked there before.
  void offer(String chatId, String text) {
    if (text.trim().isEmpty) return;
    _pending[chatId] = text.trim();
    notifyListeners();
  }

  /// The text parked for any of [chatIds], removed so it is used once.
  ///
  /// Several ids because a conversation answers to more than one: the id the
  /// link resolved to and the one the screen settled on after a merge.
  String? take(Iterable<String> chatIds) {
    for (final id in chatIds) {
      final text = _pending.remove(id);
      if (text != null) return text;
    }
    return null;
  }
}

/// Held for the app's lifetime, like [composerHandleProvider]; the open
/// conversation listens to it directly.
final composerPrefillProvider = Provider<ComposerPrefill>(
  (ref) => ComposerPrefill(),
);

/// The open conversation's way back to its newest message, for the shortcut
/// that takes it.
///
/// A registry for the same reason as [ComposerHandle]: on a two-pane window
/// the focus can be in the inbox, a sibling of the conversation, and the key
/// should still bring the conversation on screen back down.
class LatestMessageHandle {
  Object? _owner;
  bool Function()? _isAway;
  VoidCallback? _jump;

  /// Claims the handle for [owner]. [isAway] says whether there is anywhere
  /// to jump to; [jump] goes there.
  void register(
    Object owner, {
    required bool Function() isAway,
    required VoidCallback jump,
  }) {
    _owner = owner;
    _isAway = isAway;
    _jump = jump;
  }

  /// Releases it, if [owner] still holds it — see [ComposerHandle.release].
  void release(Object owner) {
    if (identical(_owner, owner)) {
      _owner = null;
      _isAway = null;
      _jump = null;
    }
  }

  /// True only while a conversation is open *and* scrolled away from its
  /// newest message — the same moment its button is on screen.
  bool get isAvailable => _isAway?.call() ?? false;

  /// Scrolls back down. False when there was nowhere to go.
  bool jump() {
    final jump = _jump;
    if (jump == null || !isAvailable) return false;
    jump();
    return true;
  }
}

final latestMessageHandleProvider = Provider<LatestMessageHandle>(
  (ref) => LatestMessageHandle(),
);

/// Whether the focused text field still has somewhere for the caret to go
/// with "to the end" — that is, it is not collapsed at the end of the text.
///
/// ⌘↓ and Ctrl+End are the text field's own keys first. Taking them from a
/// half-written draft would strand the caret mid-sentence; once it is already
/// at the end (or the field is empty) the key has nothing left to do there, and
/// carrying on to the end of the conversation is what it reads as.
bool focusedTextCanMoveToEnd() {
  final editable = FocusManager.instance.primaryFocus?.context
      ?.findAncestorStateOfType<EditableTextState>();
  if (editable == null) return false;
  final value = editable.textEditingValue;
  final selection = value.selection;
  return !(selection.isValid &&
      selection.isCollapsed &&
      selection.baseOffset >= value.text.length);
}

/// An [Action] built from a callback that can also say it is not available.
///
/// [CallbackAction] is always enabled, and always-enabled is the wrong answer
/// more often than it looks. A *disabled* action lets [Shortcuts] report the
/// key as unhandled, so it carries on to whoever else wants it: Alt+Down on a
/// one-pane window reaches the scroll view instead of being eaten by a pane
/// that is not on screen, and Escape over a dialog closes the dialog rather
/// than clearing a reply nobody can see.
class WeftGuardedAction<T extends Intent> extends Action<T> {
  WeftGuardedAction({required this.onInvoke, this.enabled});

  final void Function() onInvoke;
  final bool Function()? enabled;

  @override
  bool isEnabled(T intent) => enabled?.call() ?? true;

  @override
  Object? invoke(T intent) {
    onInvoke();
    return null;
  }
}

/// Installs Weft's app-wide keyboard bindings around [child].
///
/// Above the navigator, so the bindings work on a pushed conversation, a
/// settings screen and the inbox alike — and below the theme, so the sheet it
/// opens is drawn in the app's own colours.
class WeftShortcuts extends ConsumerStatefulWidget {
  const WeftShortcuts({
    super.key,
    required this.navigatorKey,
    required this.child,
  });

  /// How the actions reach a screen. Everything above the navigator is outside
  /// it, so `Navigator.of(context)` from here would find nothing.
  final GlobalKey<NavigatorState> navigatorKey;

  final Widget child;

  @override
  ConsumerState<WeftShortcuts> createState() => _WeftShortcutsState();
}

class _WeftShortcutsState extends ConsumerState<WeftShortcuts> {
  /// Search is already open.
  ///
  /// Pressing Cmd+F twice used to be two screens deep, and the second Escape
  /// landed the user back on a search they thought they had left.
  bool _searchOpen = false;

  /// Settings, or a new conversation, is already open — for the same reason.
  bool _settingsOpen = false;
  bool _newChatOpen = false;

  NavigatorState? get _navigator => widget.navigatorKey.currentState;
  BuildContext? get _context => widget.navigatorKey.currentContext;

  /// Whether there is a detail pane for a selection to move in.
  bool get _twoPane {
    final context = _context;
    if (context == null) return false;
    return MediaQuery.sizeOf(context).width >= kTwoPaneBreakpoint;
  }

  void _moveChat(int delta) {
    final chats = ref.read(visibleChatsProvider);
    if (chats.isEmpty) return;
    final current = ref.read(selectedChatProvider);
    final index = chats.indexWhere((chat) => chat.id == current);
    // From nowhere, "next" is the top of the list rather than the second row:
    // the user has not been anywhere yet, so there is nothing to be after.
    final next = index < 0
        ? (delta > 0 ? 0 : chats.length - 1)
        : (index + delta).clamp(0, chats.length - 1);
    final chat = chats[next];
    if (chat.id == current) return;
    ref.read(selectedChatProvider.notifier).select(chat.id);
    _readOpened(chat.id);
  }

  /// Opens the nearest conversation past the current one, in [delta]'s
  /// direction, that has something unread. Does not wrap: at the last unread
  /// one the key stops, the way the inbox list stops.
  void _moveUnread(int delta) {
    final next = _unreadNeighbour(delta);
    if (next == null) return;
    ref.read(selectedChatProvider.notifier).select(next.id);
    _readOpened(next.id);
  }

  /// Marks the chat just selected read, once its screen can still find out
  /// what was new in it.
  void _readOpened(String chatId) {
    final repository = ref.read(chatRepositoryProvider);
    ref.read(openingReadPointsProvider).remember(repository, chatId);
    repository.markRead(chatId);
  }

  Chat? _unreadNeighbour(int delta) {
    final chats = ref.read(visibleChatsProvider);
    final current = ref.read(selectedChatProvider);
    final index = chats.indexWhere((chat) => chat.id == current);
    final start = index < 0 ? (delta > 0 ? -1 : chats.length) : index;
    for (var i = start + delta; i >= 0 && i < chats.length; i += delta) {
      if (chats[i].unreadCount > 0) return chats[i];
    }
    return null;
  }

  /// The rail's entry [index]: "All" at 0, then the networks in its order.
  void _showNetwork(int index) {
    final filter = ref.read(networkFilterProvider.notifier);
    if (index == 0) {
      filter.clear();
      return;
    }
    filter.only(ref.read(availableNetworksProvider)[index - 1]);
  }

  /// The conversation "this chat" means: the one on screen, or the one
  /// selected in the inbox while it is still opening.
  ///
  /// Null on a conversation that is no chat, the AI companion's: the shortcut
  /// must neither name it to the server nor act on the chat hidden under it.
  String? get _openChatId {
    final open = ref.read(composerHandleProvider);
    return open.isRegistered ? open.chatId : ref.read(selectedChatProvider);
  }

  void _markAllRead() {
    final repository = ref.read(chatRepositoryProvider);
    for (final chat in ref.read(visibleChatsProvider)) {
      if (chat.unreadCount > 0) unawaited(repository.markRead(chat.id));
    }
    if (ref.read(companionShownProvider)) {
      ref.read(companionServiceProvider).markRead();
    }
  }

  void _openNewChat() {
    final context = _context;
    if (context == null || _newChatOpen) return;
    _newChatOpen = true;
    showNewChatSheet(context, ref).whenComplete(() => _newChatOpen = false);
  }

  void _openSettings() {
    final navigator = _navigator;
    if (navigator == null || _settingsOpen) return;
    _settingsOpen = true;
    navigator
        .push(MaterialPageRoute<void>(builder: (_) => const SettingsScreen()))
        .whenComplete(() => _settingsOpen = false);
  }

  void _openSearch() {
    final navigator = _navigator;
    if (navigator == null || _searchOpen) return;
    _searchOpen = true;
    navigator
        .push(MaterialPageRoute<void>(builder: (_) => const SearchScreen()))
        .whenComplete(() => _searchOpen = false);
  }

  void _showShortcuts() {
    final context = _context;
    if (context == null) return;
    unawaited(showShortcutsSheet(context));
  }

  @override
  Widget build(BuildContext context) {
    return Shortcuts(
      shortcuts: weftShortcutMap(),
      child: Actions(
        actions: <Type, Action<Intent>>{
          NextUnreadChatIntent: WeftGuardedAction<NextUnreadChatIntent>(
            onInvoke: () => _moveUnread(1),
            enabled: () => _twoPane && _unreadNeighbour(1) != null,
          ),
          PreviousUnreadChatIntent: WeftGuardedAction<PreviousUnreadChatIntent>(
            onInvoke: () => _moveUnread(-1),
            enabled: () => _twoPane && _unreadNeighbour(-1) != null,
          ),
          ShowNetworkIntent: _ShowNetworkAction(
            onInvoke: _showNetwork,
            count: () => ref.read(availableNetworksProvider).length + 1,
          ),
          NewChatIntent: WeftGuardedAction<NewChatIntent>(
            onInvoke: _openNewChat,
          ),
          OpenSettingsIntent: WeftGuardedAction<OpenSettingsIntent>(
            onInvoke: _openSettings,
          ),
          MarkAllReadIntent: WeftGuardedAction<MarkAllReadIntent>(
            onInvoke: _markAllRead,
          ),
          MarkChatUnreadIntent: WeftGuardedAction<MarkChatUnreadIntent>(
            onInvoke: () {
              final chatId = _openChatId!;
              ref.read(tipSignsProvider)?.markedUnread(chatId);
              unawaited(ref.read(chatRepositoryProvider).markUnread(chatId));
            },
            enabled: () => _openChatId != null,
          ),
          NextChatIntent: WeftGuardedAction<NextChatIntent>(
            onInvoke: () => _moveChat(1),
            enabled: () => _twoPane,
          ),
          PreviousChatIntent: WeftGuardedAction<PreviousChatIntent>(
            onInvoke: () => _moveChat(-1),
            enabled: () => _twoPane,
          ),
          FocusSearchIntent: WeftGuardedAction<FocusSearchIntent>(
            onInvoke: _openSearch,
          ),
          FocusComposerIntent: WeftGuardedAction<FocusComposerIntent>(
            onInvoke: () => ref.read(composerHandleProvider).focus(),
            enabled: () => ref.read(composerHandleProvider).isAvailable,
          ),
          JumpToLatestIntent: WeftGuardedAction<JumpToLatestIntent>(
            onInvoke: () => ref.read(latestMessageHandleProvider).jump(),
            enabled: () =>
                ref.read(latestMessageHandleProvider).isAvailable &&
                !focusedTextCanMoveToEnd(),
          ),
          ShowShortcutsIntent: WeftGuardedAction<ShowShortcutsIntent>(
            onInvoke: _showShortcuts,
          ),
          GoBackIntent: WeftGuardedAction<GoBackIntent>(
            onInvoke: () => unawaited(_navigator?.maybePop()),
            enabled: () => _navigator?.canPop() ?? false,
          ),
        },
        child: widget.child,
      ),
    );
  }
}

/// [ShowNetworkIntent], disabled past the end of the rail so ⌘9 on a rail of
/// three does nothing rather than something surprising.
class _ShowNetworkAction extends Action<ShowNetworkIntent> {
  _ShowNetworkAction({required this.onInvoke, required this.count});

  final ValueChanged<int> onInvoke;
  final int Function() count;

  @override
  bool isEnabled(ShowNetworkIntent intent) => intent.index < count();

  @override
  Object? invoke(ShowNetworkIntent intent) {
    onInvoke(intent.index);
    return null;
  }
}

bool get _platformUsesMetaKey =>
    defaultTargetPlatform == TargetPlatform.macOS ||
    defaultTargetPlatform == TargetPlatform.iOS;

/// [activator] as the sheet prints it — "⌘ + F", "Alt + Arrow Down".
String describeShortcut(SingleActivator activator) {
  final meta = _platformUsesMetaKey;
  return [
    if (activator.control) meta ? '⌃' : 'Ctrl',
    if (activator.meta) meta ? '⌘' : 'Meta',
    if (activator.alt) meta ? '⌥' : 'Alt',
    if (activator.shift) meta ? '⇧' : 'Shift',
    _triggerLabel(activator.trigger),
  ].join(' + ');
}

/// A run of activators that differ only in their key, as the sheet prints it
/// — "⌘ + 1–9".
String describeShortcutRange(List<SingleActivator> activators) =>
    '${describeShortcut(activators.first)}–'
    '${_triggerLabel(activators.last.trigger)}';

String _triggerLabel(LogicalKeyboardKey key) {
  // `keyLabel` is empty for a handful of keys and gives the raw name for a few
  // more; these are the ones Weft actually binds.
  if (key == LogicalKeyboardKey.enter ||
      key == LogicalKeyboardKey.numpadEnter) {
    return 'Enter';
  }
  if (key == LogicalKeyboardKey.escape) return 'Esc';
  if (key == LogicalKeyboardKey.arrowLeft) return 'Arrow Left';
  if (key == LogicalKeyboardKey.arrowUp) return 'Arrow Up';
  if (key == LogicalKeyboardKey.arrowDown) return 'Arrow Down';
  if (key == LogicalKeyboardKey.pageUp) return 'Page Up';
  if (key == LogicalKeyboardKey.pageDown) return 'Page Down';
  if (key == LogicalKeyboardKey.end) return 'End';
  if (key == LogicalKeyboardKey.delete) {
    return _platformUsesMetaKey ? '⌦' : 'Del';
  }
  if (key == LogicalKeyboardKey.backspace) {
    return _platformUsesMetaKey ? '⌫' : 'Backspace';
  }
  final label = key.keyLabel;
  return label.isEmpty ? key.debugName ?? '?' : label;
}
