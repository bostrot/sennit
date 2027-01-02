#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>
#include <vector>

#include <desktop_multi_window/desktop_multi_window_plugin.h>
#include <file_selector_windows/file_selector_windows.h>
#include <window_manager/window_manager_plugin.h>

#include "flutter/generated_plugin_registrant.h"

// Windows 10 2004 and later; older SDK headers do not name it.
#ifndef WDA_EXCLUDEFROMCAPTURE
#define WDA_EXCLUDEFROMCAPTURE 0x00000011
#endif

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  // A media window (a photo, video or PDF opened beside the chat) is a second
  // engine, and gets only the plugins its viewer uses rather than every one
  // the app does.
  DesktopMultiWindowSetWindowCreatedCallback([](void* controller) {
    auto* registry =
        reinterpret_cast<flutter::FlutterViewController*>(controller)->engine();
    FileSelectorWindowsRegisterWithRegistrar(
        registry->GetRegistrarForPlugin("FileSelectorWindows"));
    WindowManagerPluginRegisterWithRegistrar(
        registry->GetRegistrarForPlugin("WindowManagerPlugin"));
  });
  RegisterPrivacyChannel();
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

// The screen shield. WDA_EXCLUDEFROMCAPTURE leaves a window out of
// screenshots, screen recording, screen sharing, Recall's snapshots and the
// assistants that capture the screen; before Windows 10 2004 that call fails,
// and WDA_MONITOR is the fallback — the window shows black instead.
namespace {

bool g_screen_shield = false;
HWINEVENTHOOK g_shield_hook = nullptr;

void ShieldWindow(HWND window, bool on) {
  if (!on) {
    SetWindowDisplayAffinity(window, WDA_NONE);
  } else if (!SetWindowDisplayAffinity(window, WDA_EXCLUDEFROMCAPTURE)) {
    SetWindowDisplayAffinity(window, WDA_MONITOR);
  }
}

BOOL CALLBACK ShieldEach(HWND window, LPARAM) {
  ShieldWindow(window, g_screen_shield);
  return TRUE;
}

// A media window opened beside a chat comes later than the switch; it is
// caught as it is shown.
void CALLBACK OnWindowShown(HWINEVENTHOOK, DWORD, HWND window, LONG object,
                            LONG, DWORD, DWORD) {
  if (g_screen_shield && object == OBJID_WINDOW &&
      GetAncestor(window, GA_ROOT) == window) {
    ShieldWindow(window, true);
  }
}

}  // namespace

void FlutterWindow::RegisterPrivacyChannel() {
  g_shield_hook = SetWinEventHook(EVENT_OBJECT_SHOW, EVENT_OBJECT_SHOW, nullptr,
                                  OnWindowShown, GetCurrentProcessId(), 0,
                                  WINEVENT_OUTOFCONTEXT);
  privacy_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "com.bostrot.weft/privacy",
          &flutter::StandardMethodCodec::GetInstance());
  privacy_channel_->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result) {
        if (call.method_name() != "setScreenShield") {
          result->NotImplemented();
          return;
        }
        bool on = false;
        if (const auto* args =
                std::get_if<flutter::EncodableMap>(call.arguments())) {
          auto it = args->find(flutter::EncodableValue("on"));
          if (it != args->end()) {
            if (const auto* value = std::get_if<bool>(&it->second)) {
              on = *value;
            }
          }
        }
        g_screen_shield = on;
        // Every window of this thread: the main one and any media window.
        EnumThreadWindows(GetCurrentThreadId(), ShieldEach, 0);
        result->Success(flutter::EncodableValue(false));
      });
}

namespace {

BOOL CALLBACK CollectMediaWindow(HWND window, LPARAM windows) {
  wchar_t name[64] = {};
  GetClassNameW(window, name, 64);
  if (wcscmp(name, L"FLUTTER_MULTI_WINDOW_WIN32_WINDOW") == 0) {
    reinterpret_cast<std::vector<HWND>*>(windows)->push_back(window);
  }
  return TRUE;
}

// Closes the media windows still open (desktop_multi_window's window class).
// Their engines would otherwise only be taken down as the process exits, when
// the threads they wait for are already gone.
void CloseMediaWindows() {
  std::vector<HWND> windows;
  EnumThreadWindows(GetCurrentThreadId(), CollectMediaWindow,
                    reinterpret_cast<LPARAM>(&windows));
  for (HWND window : windows) {
    DestroyWindow(window);
  }
}

}  // namespace

void FlutterWindow::OnDestroy() {
  // Before the main engine, which the closing windows still report to.
  CloseMediaWindows();
  if (g_shield_hook) {
    UnhookWinEvent(g_shield_hook);
    g_shield_hook = nullptr;
  }
  privacy_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
