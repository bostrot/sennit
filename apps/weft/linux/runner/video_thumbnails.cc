#include <dlfcn.h>
#include <fc_native_video_thumbnail/fc_native_video_thumbnail_plugin.h>
#include <gio/gio.h>

// The generated plugin registrant calls this, and the plugin's own library
// has the real one. The app does not link to that library, because it needs
// the FFmpeg version the build machine had and the app would not start
// without it: see ../CMakeLists.txt. Here it is loaded if it can be; if not,
// videos have no thumbnail and everything else works.
void fc_native_video_thumbnail_plugin_register_with_registrar(
    FlPluginRegistrar* registrar) {
  g_autofree gchar* executable = g_file_read_link("/proc/self/exe", nullptr);
  if (executable == nullptr) return;
  g_autofree gchar* directory = g_path_get_dirname(executable);
  g_autofree gchar* library =
      g_build_filename(directory, "lib",
                       "libfc_native_video_thumbnail_plugin.so", nullptr);

  // Never closed: the plugin's GObject types stay registered.
  void* handle = dlopen(library, RTLD_NOW | RTLD_LOCAL);
  if (handle == nullptr) {
    g_message("Video thumbnails are off: %s", dlerror());
    return;
  }
  auto register_plugin =
      reinterpret_cast<void (*)(FlPluginRegistrar*)>(dlsym(
          handle, "fc_native_video_thumbnail_plugin_register_with_registrar"));
  if (register_plugin == nullptr) {
    g_message("Video thumbnails are off: %s", dlerror());
    return;
  }
  register_plugin(registrar);
}
