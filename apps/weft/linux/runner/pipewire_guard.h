#ifndef RUNNER_PIPEWIRE_GUARD_H_
#define RUNNER_PIPEWIRE_GUARD_H_

// Keeps libmpv from freezing the app on a system without a PipeWire server.
//
// Every time libmpv lists the audio devices or opens one it also tries
// PipeWire: it starts PipeWire's client threads, fails to connect and stops
// them at once. Now and then one of those threads misses the stop, libmpv
// waits for it for good, and the voice message never loads or never ends;
// closing the player then freezes the window too.
//
// There are two such threads: libmpv's own loop, started before anything else,
// and the data thread of the client context. Neither can start without
// PipeWire's plugins, because every loop is made by one of them; a missing
// client configuration stops only the second. So when no server answers, this
// points PipeWire at a plugin folder that cannot exist, and libmpv goes on to
// PulseAudio or ALSA as it would have anyway. With a server running nothing is
// touched.
//
// Changes the environment, so call it before any other thread exists.
void disable_pipewire_without_server();

#endif  // RUNNER_PIPEWIRE_GUARD_H_
