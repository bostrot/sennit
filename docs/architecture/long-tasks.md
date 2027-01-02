---
type: reference
title: Long Tasks
created: 2026-12-29
tags:
  - background
  - notifications
  - downloads
related:
  - '[[notifications]]'
  - '[[backup-restore]]'
  - '[[attachment-pipeline]]'
---

# Long Tasks

Anything that can take longer than about ten seconds goes through one place,
`BackgroundWork` (`apps/weft/lib/services/background/background_work.dart`).
A task calls `begin` or `run`, reports how far it is, and ends as done, failed
or quiet. It does not know about services, notifications or iOS.

## What the user sees

- Nothing for the first three seconds, so a short task never flashes. When the
  app is left earlier, the task is handed to the system at once, and Android
  holds the notification back for up to ten seconds by itself.
- One quiet, ongoing notification for everything that runs: the task and its
  bar, or "2 tasks are running" with a line for each.
- Cancel or Pause where stopping halfway is safe, and only with one task.
- A tap opens the task's page (`weft://models`, `weft://backup`,
  `weft://search`, `weft://web`).
- At the end it goes away. "Done" is said only when the app is not open, a
  failure always, and nothing about a task too short to have been shown.
- No name of a chat, a person or a file, ever. A model's own name is fine.

With notifications off the work runs all the same. The app offers them once,
when the user starts a download or a backup (`askForTaskNotifications`).

## Android

| piece | does |
| --- | --- |
| `LongTaskService` | a `dataSync` foreground service that keeps the process and the processor on; does no work itself |
| `LongTasks` | the channel, the one notification, and what is planned for later |
| `TaskOwners` | which engine has which tasks: each window speaks only for itself, and the engine without one hands over to a window |
| `LongTaskWorker` | a WorkManager job that goes on when the service was refused, its time is up, or the process was ended |
| `LongTaskEngine` | a Flutter engine without a window (`--long-tasks`) for downloads while the app is closed |

The service is started with `startService`, while the app is in front or was a
moment ago. `startForegroundService` would let Android crash the app when a
task ends before the service is up. Android 15 allows this kind of service six
hours a day; `onTimeout` stops it in time and the worker takes over.

There is one window at a time (`OneWindow.kt`, see "One window" in
[notifications.md](notifications.md)). When one closes while the next is
opening, the notification is about the first that has a task, and the service
stays until none has any.

Known limit: the worker has two jobs, one that comes with the period and one
planned for as soon as there is a network. When both run at once, the first to
end stops the engine the other still needs. Nothing is lost, the download goes
on later from its last byte, but it takes longer.

## iPhone and iPad

- Models: a background `URLSession`. The system downloads with the app
  suspended or ended by the system, and the next start finds the same task
  again. Swiping the app away in the app switcher cancels it; that is the
  system's rule. The download then starts over with the app.
- Everything else: about half a minute (`beginBackgroundTask`), and from iOS 26
  a continued processing task, which the system shows itself and which goes on
  while it gets further. When the time ends, the task pauses and goes on with
  the app. The app says so beside the progress and in a notification.
- Attachments from 8 MB are sent by the system, with or without the app, so no
  pause is announced while one is on its way.

## Desktop

Progress in the app. Nothing suspends a desktop process, so there is no host.

## Model downloads

`ModelInstaller` keeps a `.wanted` file in the model's folder from the moment
the user asks until the model is there or they cancel. That file is the only
record, so whoever starts next goes on: the app, or the worker's engine.

- On Android and desktops the bytes go straight into the target file and the
  next request asks for the rest (`Range`).
- A file lock keeps the app and the worker's engine from writing at once.
- A finished file is checked against its SHA-256 before the model counts as
  installed. A mismatch deletes it.
- Without a network the task waits and goes on by itself. After two minutes it
  gives the service back.
- Cancel is looked for twice a second, also when no bytes arrive.
- A download that a version up to 1.0.53 had under way when it was updated goes
  on by itself, but from zero: its bytes were in a file of the plugin's.

## Attachments

What was sent is written down with a copy of the file before anything else
happens to it, and the next start goes on. See "Sent means kept" in
[attachment-pipeline.md](attachment-pipeline.md). Nothing is sent while the app
is closed, except what the system transfers on an iPhone; an upload of that
kind that outlived its app is cancelled, because its answer reaches nobody.

The notification counts a file until its message is out, not just uploaded
(`reflectMessages`). Without a connection it says that it waits for the network
and does not keep the processor awake.

## The search index

`EmbeddingBackfill` starts only while the app is in front, and goes on after
that for as long as `BackgroundWork.keepsRunning` says so. The queue is in the
database, so stopping between two batches loses nothing. Nothing starts and
nothing is retried in the background, and with the app away it stops when the
battery is low or Battery Saver is on.

## Links

A tap opens a `weft://` link through `WeftIntents`, on Android from the intent
and on iPhone from `WeftLinks`. `LinkHold` keeps one that started the app until
the stores are open.

## Adding a task

1. `begin` or `run` with a plain title in all languages.
2. `onStop` only where stopping halfway is safe.
3. `tellsPause` when the user started it and would wait for it.
4. Make it able to go on: after an end by the system it must neither do things
   twice nor lose anything.
