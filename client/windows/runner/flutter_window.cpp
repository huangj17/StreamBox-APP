#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <windows.h>

#include <optional>
#include <variant>

#include "flutter/generated_plugin_registrant.h"

namespace {

// The magnet engine (bundled rqbit.exe) is put in this job: when StreamBox
// exits, even by crashing, the last handle closes and Windows ends rqbit too.
// Only rqbit goes in the job, never the app itself, so programs the app opens
// (the browser for updates) are not killed with it.
HANDLE MagnetJob() {
  static HANDLE job = [] {
    HANDLE handle = CreateJobObjectW(nullptr, nullptr);
    if (handle != nullptr) {
      JOBOBJECT_EXTENDED_LIMIT_INFORMATION info = {};
      info.BasicLimitInformation.LimitFlags =
          JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
      if (!SetInformationJobObject(handle, JobObjectExtendedLimitInformation,
                                   &info, sizeof(info))) {
        CloseHandle(handle);
        handle = nullptr;
      }
    }
    return handle;
  }();
  return job;
}

bool BindToMagnetJob(DWORD pid) {
  HANDLE job = MagnetJob();
  if (job == nullptr) {
    return false;
  }
  HANDLE process =
      OpenProcess(PROCESS_SET_QUOTA | PROCESS_TERMINATE, FALSE, pid);
  if (process == nullptr) {
    return false;
  }
  const BOOL ok = AssignProcessToJobObject(job, process);
  CloseHandle(process);
  return ok != FALSE;
}

}  // namespace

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
  magnet_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "com.streambox/magnet",
          &flutter::StandardMethodCodec::GetInstance());
  magnet_channel_->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result) {
        if (call.method_name() != "bindChild") {
          result->NotImplemented();
          return;
        }
        int64_t pid = 0;
        if (const auto* pid32 = std::get_if<int32_t>(call.arguments())) {
          pid = *pid32;
        } else if (const auto* pid64 = std::get_if<int64_t>(call.arguments())) {
          pid = *pid64;
        }
        if (pid <= 0 || pid > MAXDWORD) {
          result->Error("bad_args", "bindChild needs a process id");
          return;
        }
        result->Success(flutter::EncodableValue(
            BindToMagnetJob(static_cast<DWORD>(pid))));
      });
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

void FlutterWindow::OnDestroy() {
  magnet_channel_ = nullptr;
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
