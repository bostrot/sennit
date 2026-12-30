## Unreleased

* `WeftPalette.searchMark` and `WeftPalette.onSearchMark`: the marker behind a
  searched word, and the ink on it.
* `WeftNoticeCard`: a notice under a conversation's bar, as a rounded card in
  line with the bar's pills. `WeftFloatingSurface` takes a `color`.
* `MacToolbar` and `MacSearchField` grow when large text needs more than their
  52 and 24 points; at sizes that fit, nothing changes. `macToolbarHeightFor`
  is the height for content laid out around the toolbar, and `macSizedToolbar`
  gives a `Scaffold` a bar of that height.
* `WeftDesignTokens.chatByTopic`: whether a chat has chips over its messages
  and marks the open question. Off by default.
* `WeftMessageFrame.outline`: a line around one message. None by default.
* `messageLine`: a message in one line, as `ChatTile` shows it, for other
  places that name what was said last.
* `WeftFloatingSurface`: what a control that floats over other content stands
  on: a round button or a pill, with an edge under high contrast and a ring
  while a field inside has the focus.
* `WeftPalette.onUnreadDot` and `WeftPalette.selection`: the count on the
  unread badge, and what is behind a chosen row. By default the colours these
  already had.
* `WeftGround`: the colour widgets stand on where that is not the page, for the
  ring around an avatar's badge.
* `WeftSuggestionCard`: something found in a chat as a large card, with the
  day and what it is in big type, one button to take it and one to put it
  away. `loudTone` gives such cards their colours, from `WeftPalette.loud`,
  always with readable ink.
* `WeftTypingBubble`: the three dots shown while someone is writing, moved here
  from the app's chat view. The app passes the name and the screen-reader label.
* `ChatTile` takes a `mutedLabel` that replaces the word "muted" in the mute
  glyph's tooltip and the row's screen-reader sentence, so an app can say
  "Muted until 15:30" for a mute with an end. Null keeps
  `WeftDesignStrings.muted`.
* `WeftAvatar`: the screen-reader clauses after the name ("on Signal",
  "merged across 2 networks: …", "online") come from
  `WeftDesignStringsScope` instead of fixed English. `WeftDesignStrings` takes
  an `onNetwork` clause for the single-network case; English is the default.
* `MacSearchField`: Escape empties a field with text in it and leaves an
  empty one, as the system's search fields do; mid-composition it is left to
  the input method. The clear button now appears as soon as something is typed,
  rather than on the next focus change, because the field listens to its
  controller instead of relying on its parent to rebuild.
* `MacSearchField` takes a `clearLabel` for its clear button's tooltip and
  accessibility label, which was fixed English. The button now answers across
  the field's full 24pt height instead of only on its 13pt glyph, and the focus
  ring is painted over the field rather than inset into it, so focusing no
  longer shrinks the button or nudges the contents.

## 0.0.2

* Added `WeftPalette.callAccept` and `WeftPalette.callDecline`. Fixed colours
  rather than scheme-derived ones, and deliberately not `ColorScheme.error`:
  green-answers and red-hangs-up are learned from every phone the user has held,
  and an error is something that went wrong while hanging up is not.

## 0.0.1

* TODO: Describe initial release.
