#include "pipewire_guard.h"

#include <errno.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

#include <string>

// Whether something listens on the socket at |path|. A socket file left
// behind by a server that is gone does not count.
static bool answers(const std::string& path) {
  sockaddr_un address = {};
  address.sun_family = AF_UNIX;
  if (path.size() >= sizeof(address.sun_path)) return false;
  memcpy(address.sun_path, path.c_str(), path.size() + 1);

  const int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
  // Nothing learnt, so nothing changed.
  if (fd < 0) return true;
  // EAGAIN: it is there, and busy.
  const bool connected =
      connect(fd, reinterpret_cast<sockaddr*>(&address), sizeof(address)) ==
          0 ||
      errno == EAGAIN;
  close(fd);
  return connected;
}

// Looks where PipeWire's own client looks (module-protocol-native).
static bool server_running() {
  const char* remote = getenv("PIPEWIRE_REMOTE");
  const std::string name =
      remote != nullptr && *remote != '\0' ? remote : "pipewire-0";
  if (name[0] == '/') return answers(name);
  // A list of servers: somebody's own setup, left alone.
  if (name[0] == '[') return true;

  for (const char* variable :
       {"PIPEWIRE_RUNTIME_DIR", "XDG_RUNTIME_DIR", "USERPROFILE"}) {
    const char* directory = getenv(variable);
    if (directory == nullptr) continue;
    if (answers(std::string(directory) + "/" + name)) return true;
    break;
  }
  return answers("/run/pipewire/" + name);
}

void disable_pipewire_without_server() {
  if (server_running()) return;
  setenv("PIPEWIRE_CONFIG_DIR", "/dev/null", 1);
  // It reports the missing configuration on every attempt otherwise.
  setenv("PIPEWIRE_DEBUG", "0", 0);
}
