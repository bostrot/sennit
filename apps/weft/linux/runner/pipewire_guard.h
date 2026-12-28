#ifndef RUNNER_PIPEWIRE_GUARD_H_
#define RUNNER_PIPEWIRE_GUARD_H_

// Keeps libmpv from freezing the app on a system without a PipeWire server.
//
// Every time libmpv lists the audio devices it also tries PipeWire: it starts
// PipeWire's client threads, fails to connect and stops them at once. Now and
// then one of those threads misses the stop, libmpv waits for it for good,
// and the voice message never loads or never ends; closing the player then
// freezes the window too.
//
// Without a client configuration PipeWire gives up before it starts a thread,
// and libmpv goes on to PulseAudio or ALSA as it would have anyway. So when no
// server answers, this points PipeWire at a configuration folder that cannot
// exist. With a server running nothing is touched.
//
// Changes the environment, so call it before any other thread exists.
void disable_pipewire_without_server();

#endif  // RUNNER_PIPEWIRE_GUARD_H_
