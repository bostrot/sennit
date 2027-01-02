---
type: reference
title: To-dos in Home Assistant
created: 2026-12-25
tags:
  - todo
  - home-assistant
related:
  - '[[apple-reminders]]'
  - '[[multi-device]]'
  - '[[todo-order]]'
---

# To-dos in Home Assistant

The to-do list and one to-do list in Home Assistant can be kept the same,
both ways. Off unless switched on in the to-do settings. It uses the address
and token from Settings › Tools & connections › Integrations, and is not in Sennit Web.

| Piece | Where | What it does |
| --- | --- | --- |
| Socket | `services/integrations/home_assistant_socket.dart` | One signed-in websocket: commands, a subscription, faults by kind |
| Seam | `services/todo/home_assistant/home_assistant_list.dart` | `HomeAssistantLists`: the lists, one list's items, writes |
| Comparing | `services/todo/sync/todo_plan.dart` | `planList`, a pure function, shared with [[apple-reminders]] |
| Rounds | `services/todo/sync/todo_list_sync.dart` | `TodoListSync`, shared as well |
| When | `services/todo/home_assistant/home_assistant_todo_sync.dart` | `HomeAssistantTodoSync`: links, what is gone, other devices, switching on and off |
| Settings | `features/todo/todo_home_assistant_settings.dart` | The switch, the list, what is wrong |

Earlier builds only added new to-dos to a list (`todo.ha_sync`). That goes on
for whoever had it until they turn the sync on, which ends it, or stop it.

## What goes where

Title, day and done. Never the chat, the message, a room id or a link: other
people in the home may see the list.

- Sennit's to-dos have a day and no time or note. A time or note set in Home
  Assistant stays there. The time moves along when the day changes in Sennit.
- `supported_features` says what a list takes. A shopping list has no dates,
  so they stay in Sennit, and the settings say so.
- Priority and order stay in Sennit, and the settings say so. Home Assistant
  has no priority. Its lists have an order, but no item says when it was moved
  or by whom, and some lists sort themselves, so two sides would keep undoing
  each other. See [[todo-order]].
- To-dos that were done before the list was connected are not added.

## One to-do, one item

An item has no room for a link, so `todo.ha_link.<to-do id>` holds its `uid`
and is shared between the user's devices.

- **First connection**: same title, day and state is the same to-do. The rest
  is added on either side. Nothing is deleted.
- **An item made in Home Assistant** becomes a to-do whose id is made from its
  `uid`, the same on every device.
- **Several devices**: the one a to-do was typed on adds it at once. The
  others wait 45 to 90 seconds for the link first. If two add it anyway, the
  one whose link loses takes its own item out again.
- **Items without a `uid`** are matched by title. Titles that are there twice
  are left alone. Home Assistant cannot delete such items by id, so neither
  does Sennit.

## Changes and conflicts

`ha_todo.base` holds what both sides said when they were last the same. Each
of title, day and done is taken from the side that differs from it.

Home Assistant does not say when an item was changed. Where both sides differ,
Home Assistant wins only when Sennit's change is older than the last moment
the item was known to be unchanged. Otherwise Sennit wins. A change beats a
deletion.

## What counts as deleted

Only an item Sennit had linked, missing from good answers for 30 seconds. Home
Assistant answers with an empty list for one that is unavailable, so its state
is read as well, and an unavailable list is no answer. Neither is an error, a
refused token or a list that no longer exists.

Sennit asks first when all of the linked items are gone and there were three
or more, when three or more open ones and at least half are, or when ten or
more open ones are. Clearing away the finished ones is not asked about.

At another address, with none of the known items in the list, nothing is
changed until the user says it is the right one.

## How soon

Open, Sennit listens on the websocket, so a change shows within a second or
two. A Home Assistant too old for that is looked at every minute. Without an
answer it tries again after 1, 2, 5 and then every 15 minutes; a refused
token waits for the user.

Closed, nothing runs. A phone sends what is waiting and closes the socket when
the app goes to the background, and catches up when it is opened. There is no
background connection.

## Points and reminders

A to-do ticked in Home Assistant counts once, like one ticked in Sennit. It
does not say who ticked it. The sync sets no reminder of its own.

## Switching off

Switching off, or choosing another list, asks whether to keep or remove what
Sennit put there. Items made in Home Assistant always stay. A removal that is
cut short is finished later, unless the same list is connected again first.
The switch holds for all of the user's devices.

The `ha_todo.*` keys stay on the device and out of backups. The token stays in
secure storage. Titles are never logged.

## Testing

`test/home_assistant_todo_sync_test.dart` plays several devices on one made-up
server. `test/home_assistant_live_test.dart` runs against a real one in a
container of your own and is skipped otherwise; its header says how.
