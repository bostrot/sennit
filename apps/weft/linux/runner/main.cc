#include "my_application.h"
#include "pipewire_guard.h"

int main(int argc, char** argv) {
  // First: it changes the environment, which is only safe with one thread.
  disable_pipewire_without_server();

  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
