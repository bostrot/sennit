---
type: reference
title: To-do order and priority
created: 2026-12-26
tags:
  - todo
related:
  - '[[apple-reminders]]'
  - '[[home-assistant-todos]]'
  - '[[multi-device]]'
  - '[[companion-tools]]'
---

# To-do order and priority

| Piece | Where | What it does |
| --- | --- | --- |
| Words | `services/todo/todo_words.dart` | What says "urgent", "no rush", "by Monday" in every app language |
| Rules | `services/todo/todo_priority.dart` | `judgeTodo`, a pure function: a to-do in, its level and why out |
| Marks | `services/todo/todo_marks.dart` | What is kept beside a to-do: level by hand, places, signals |
| Order | `services/todo/todo_order.dart` | The four orders, places between two others, `TodoArrangement` |
| Providers | `app/todo_order_providers.dart` | `todosInOrderProvider`, the one place that sorts |

## Priority

High, normal or low; normal shows nothing. Worked out on the device, without
a model. Each reason has a weight, three make it high, less than nothing low:

| Reason | Weight |
| --- | --- |
| Overdue, or due today | 4 |
| Urgent; a last day named within a week; asked twice, an hour apart | 3 |
| Money or an office | 2, and 3 when due within a week |
| Tomorrow; somebody waiting for two days; a promise two days old | 2 |
| Due in two or three days; asked once; a promise; from a pinned person | 1 |
| Nobody asked, no day, untouched for 30 days | −1 |
| "No rush", unless it is due | −3 |

The to-do says why in at most two reasons, never a number. In a group it says
"someone", because who asked is not kept.

An AI model that reviews a chat for to-dos anyway may add a priority to that
answer. It counts only where the rules come to normal. Nothing is sent for
priority alone. Whether somebody asked again is found on the device, from the
words the message shares with the title, for chats the user has not left out.

A level set by hand always stands. "Automatic" gives it back, and the switch
in the to-do settings turns the rules off.

## Order

- **Smart**: overdue, today, high, then by day. In the first two everything
  presses, so only low goes last there.
- **By day** ignores priority. **By chat** has the most pressing chat first.
- **My order** has new to-dos on top until they are moved.

The Now page and the companion use the chosen order, and Smart in place of
"By chat". Done to-dos come last.

A drag in Smart writes one row: that to-do now sorts as if it had the day,
the level and the age of the one it was dropped on, so it moves on together
with it. "Third in the list" would let others pass as soon as something is
done. A small pin marks it. Setting a priority or another day, in Sennit or in the
list it is synced with, or "Automatic", ends it.

Places are digits compared as text. A new place lies between its neighbours',
so moving one to-do changes no other.

Levels change by themselves, at midnight or when somebody asks again. The
list takes its order when it comes into view, after 30 seconds away as well,
and holds it. Only what the user moves or changes goes to its new place.

Smart is the order for everybody who has not chosen one. Somebody who had
to-dos before the list was sorted is told once, in a line they can close, where
to change it (`todo.order_note_closed`).

The sheet that shares to-dos lists them in the same order, and holds it too.

## Rows and device sync

Everything is in rows of its own: `todo.prio.<id>`, `todo.pin.<id>`,
`todo.place.<id>`, `todo.signal.<id>`, `todo.order` and `todo.auto_priority`.
Builds from before write a to-do's own row back without what they do not
know; they cannot drop what is not in it. Device sync weighs each row by
itself, so two devices that move two to-dos both keep their move. For the
same one, the later wins. Signals are put together from both.

Signals are times and yes or no, never words of a message.
