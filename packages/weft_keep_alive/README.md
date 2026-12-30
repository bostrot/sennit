# weft_keep_alive

A foreground service for the seconds a reply from a notification needs. Android
only; elsewhere `KeepAlive.start` answers false.

A plugin rather than code of the app, because `flutter_local_notifications`
runs a notification's button in an engine it makes itself, and an engine only
gets the channels of plugins. That plugin's own service does not catch
Android's refusal, and the app crashed with the reply in it.
