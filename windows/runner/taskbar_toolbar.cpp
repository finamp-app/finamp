#include "taskbar_toolbar.h"

#include <flutter/standard_method_codec.h>
#include <flutter_windows.h>

#include "resource.h"

namespace {

constexpr UINT kButtonPrev = 1001;
constexpr UINT kButtonPlayPause = 1002;
constexpr UINT kButtonNext = 1003;

std::wstring Utf16FromUtf8(const std::string& utf8) {
  if (utf8.empty()) {
    return std::wstring();
  }
  int target_length = ::MultiByteToWideChar(
      CP_UTF8, MB_ERR_INVALID_CHARS, utf8.data(),
      static_cast<int>(utf8.size()), nullptr, 0);
  if (target_length <= 0) {
    return std::wstring();
  }
  std::wstring utf16(static_cast<size_t>(target_length), L'\0');
  int converted = ::MultiByteToWideChar(
      CP_UTF8, MB_ERR_INVALID_CHARS, utf8.data(),
      static_cast<int>(utf8.size()), utf16.data(), target_length);
  if (converted <= 0) {
    return std::wstring();
  }
  return utf16;
}

bool IsTaskbarLightTheme() {
  DWORD light_mode = 0;
  DWORD size = sizeof(light_mode);
  LSTATUS status = ::RegGetValueW(
      HKEY_CURRENT_USER,
      L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
      L"SystemUsesLightTheme", RRF_RT_REG_DWORD, nullptr, &light_mode, &size);
  return status == ERROR_SUCCESS && light_mode != 0;
}

int GetSmallIconSize(HWND hwnd, std::optional<UINT> dpi_override) {
  UINT dpi = dpi_override.value_or(0);
  if (dpi == 0) {
    HMONITOR monitor = ::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
    dpi = FlutterDesktopGetDpiForMonitor(monitor);
  }
  if (dpi == 0) {
    dpi = 96;
  }
  return ::MulDiv(16, static_cast<int>(dpi), 96);
}

HICON LoadResourceIcon(HINSTANCE instance, int resource_id, int size) {
  return static_cast<HICON>(::LoadImageW(instance, MAKEINTRESOURCEW(resource_id),
                                         IMAGE_ICON, size, size,
                                         LR_DEFAULTCOLOR));
}

}  // namespace

TaskbarToolbar::TaskbarToolbar(HWND hwnd, flutter::BinaryMessenger* messenger)
    : hwnd_(hwnd) {
  taskbar_button_created_msg_ =
      ::RegisterWindowMessageW(L"TaskbarButtonCreated");
  if (taskbar_button_created_msg_ != 0) {
    ::ChangeWindowMessageFilterEx(hwnd_, taskbar_button_created_msg_,
                                  MSGFLT_ALLOW, nullptr);
  }
  ::ChangeWindowMessageFilterEx(hwnd_, WM_COMMAND, MSGFLT_ALLOW, nullptr);

  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "com.unicornsonlsd.finamp/windows_taskbar",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) { HandleMethodCall(call, std::move(result)); });

  if (::IsWindowVisible(hwnd_)) {
    OnTaskbarButtonCreated();
  }
}

TaskbarToolbar::~TaskbarToolbar() {
  if (channel_) {
    channel_->SetMethodCallHandler(nullptr);
  }
  DestroyIcons();
}

std::optional<LRESULT> TaskbarToolbar::HandleMessage(HWND /*hwnd*/,
                                                     UINT message,
                                                     WPARAM wparam,
                                                     LPARAM /*lparam*/) noexcept {
  if (taskbar_button_created_msg_ != 0 &&
      message == taskbar_button_created_msg_) {
    OnTaskbarButtonCreated();
    return std::nullopt;
  }

  switch (message) {
    case WM_COMMAND: {
      if (HIWORD(wparam) == THBN_CLICKED && channel_) {
        switch (LOWORD(wparam)) {
          case kButtonPrev:
            channel_->InvokeMethod(
                "onButtonClicked",
                std::make_unique<flutter::EncodableValue>(
                    std::string("previous")));
            return 0;
          case kButtonPlayPause:
            channel_->InvokeMethod(
                "onButtonClicked",
                std::make_unique<flutter::EncodableValue>(
                    std::string("togglePlayback")));
            return 0;
          case kButtonNext:
            channel_->InvokeMethod(
                "onButtonClicked",
                std::make_unique<flutter::EncodableValue>(std::string("next")));
            return 0;
          default:
            break;
        }
      }
      break;
    }

    case WM_SHOWWINDOW: {
      if (wparam == TRUE && buttons_added_) {
        ApplyToolbarState();
      }
      break;
    }

    case WM_DPICHANGED: {
      ApplyToolbarState(static_cast<UINT>(LOWORD(wparam)));
      break;
    }

    case WM_SETTINGCHANGE:
    case WM_DWMCOLORIZATIONCOLORCHANGED: {
      if (loaded_light_theme_ != IsTaskbarLightTheme()) {
        ApplyToolbarState();
      }
      break;
    }

    default:
      break;
  }

  return std::nullopt;
}

void TaskbarToolbar::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (call.method_name() != "updateToolbar") {
    result->NotImplemented();
    return;
  }

  const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
  if (!args) {
    result->Error("INVALID_ARGS", "Expected map arguments");
    return;
  }

  auto get_bool = [args](const char* key, bool* out) {
    auto it = args->find(flutter::EncodableValue(key));
    if (it != args->end()) {
      if (const auto* val = std::get_if<bool>(&it->second)) {
        *out = *val;
      }
    }
  };

  auto get_wstring = [args](const char* key, std::wstring* out) {
    auto it = args->find(flutter::EncodableValue(key));
    if (it != args->end()) {
      if (const auto* val = std::get_if<std::string>(&it->second)) {
        *out = Utf16FromUtf8(*val);
      }
    }
  };

  get_bool("hasTrack", &state_.has_track);
  get_bool("isPlaying", &state_.is_playing);
  get_wstring("prevTooltip", &state_.prev_tooltip);
  get_wstring("playPauseTooltip", &state_.play_pause_tooltip);
  get_wstring("nextTooltip", &state_.next_tooltip);

  ApplyToolbarState();
  result->Success();
}

void TaskbarToolbar::OnTaskbarButtonCreated() {
  taskbar_list_.Reset();
  buttons_added_ = false;

  HRESULT hr = ::CoCreateInstance(CLSID_TaskbarList, nullptr,
                                  CLSCTX_INPROC_SERVER,
                                  IID_PPV_ARGS(&taskbar_list_));
  if (FAILED(hr) || !taskbar_list_) {
    return;
  }

  hr = taskbar_list_->HrInit();
  if (FAILED(hr)) {
    taskbar_list_.Reset();
    return;
  }

  if (!EnsureIconsLoaded()) {
    return;
  }

  THUMBBUTTON buttons[3];
  BuildThumbButtons(buttons);

  hr = taskbar_list_->ThumbBarAddButtons(hwnd_, ARRAYSIZE(buttons), buttons);
  if (FAILED(hr)) {
    hr = taskbar_list_->ThumbBarUpdateButtons(hwnd_, ARRAYSIZE(buttons),
                                              buttons);
  }
  if (SUCCEEDED(hr)) {
    buttons_added_ = true;
  }
}

void TaskbarToolbar::ApplyToolbarState(std::optional<UINT> dpi_override) {
  if (!buttons_added_ || !taskbar_list_ || !::IsWindowVisible(hwnd_)) {
    return;
  }
  if (!EnsureIconsLoaded(dpi_override)) {
    return;
  }

  THUMBBUTTON buttons[3];
  BuildThumbButtons(buttons);
  taskbar_list_->ThumbBarUpdateButtons(hwnd_, ARRAYSIZE(buttons), buttons);
}

bool TaskbarToolbar::EnsureIconsLoaded(std::optional<UINT> dpi_override) {
  const int desired_size = GetSmallIconSize(hwnd_, dpi_override);
  const bool light_theme = IsTaskbarLightTheme();

  if (prev_icon_ && play_icon_ && pause_icon_ && next_icon_ &&
      loaded_icon_size_ == desired_size && loaded_light_theme_ == light_theme) {
    return true;
  }

  DestroyIcons();

  HINSTANCE instance = ::GetModuleHandleW(nullptr);
  // Light taskbar background requires dark (black) glyphs; dark taskbar uses
  // white glyphs.
  const int prev_id =
      light_theme ? IDI_TASKBAR_PREV_BLACK : IDI_TASKBAR_PREV_WHITE;
  const int play_id =
      light_theme ? IDI_TASKBAR_PLAY_BLACK : IDI_TASKBAR_PLAY_WHITE;
  const int pause_id =
      light_theme ? IDI_TASKBAR_PAUSE_BLACK : IDI_TASKBAR_PAUSE_WHITE;
  const int next_id =
      light_theme ? IDI_TASKBAR_NEXT_BLACK : IDI_TASKBAR_NEXT_WHITE;

  prev_icon_ = LoadResourceIcon(instance, prev_id, desired_size);
  play_icon_ = LoadResourceIcon(instance, play_id, desired_size);
  pause_icon_ = LoadResourceIcon(instance, pause_id, desired_size);
  next_icon_ = LoadResourceIcon(instance, next_id, desired_size);

  loaded_icon_size_ = desired_size;
  loaded_light_theme_ = light_theme;

  return prev_icon_ && play_icon_ && pause_icon_ && next_icon_;
}

void TaskbarToolbar::DestroyIcons() {
  if (prev_icon_) {
    ::DestroyIcon(prev_icon_);
    prev_icon_ = nullptr;
  }
  if (play_icon_) {
    ::DestroyIcon(play_icon_);
    play_icon_ = nullptr;
  }
  if (pause_icon_) {
    ::DestroyIcon(pause_icon_);
    pause_icon_ = nullptr;
  }
  if (next_icon_) {
    ::DestroyIcon(next_icon_);
    next_icon_ = nullptr;
  }
}

void TaskbarToolbar::BuildThumbButtons(THUMBBUTTON (&buttons)[3]) const {
  ::ZeroMemory(buttons, sizeof(buttons));
  const THUMBBUTTONFLAGS flags =
      state_.has_track ? THBF_ENABLED : THBF_DISABLED;

  buttons[0].dwMask = THB_ICON | THB_TOOLTIP | THB_FLAGS;
  buttons[0].iId = kButtonPrev;
  buttons[0].hIcon = prev_icon_;
  buttons[0].dwFlags = flags;
  wcsncpy_s(buttons[0].szTip, state_.prev_tooltip.c_str(), _TRUNCATE);

  buttons[1].dwMask = THB_ICON | THB_TOOLTIP | THB_FLAGS;
  buttons[1].iId = kButtonPlayPause;
  buttons[1].hIcon = state_.is_playing ? pause_icon_ : play_icon_;
  buttons[1].dwFlags = flags;
  wcsncpy_s(buttons[1].szTip, state_.play_pause_tooltip.c_str(), _TRUNCATE);

  buttons[2].dwMask = THB_ICON | THB_TOOLTIP | THB_FLAGS;
  buttons[2].iId = kButtonNext;
  buttons[2].hIcon = next_icon_;
  buttons[2].dwFlags = flags;
  wcsncpy_s(buttons[2].szTip, state_.next_tooltip.c_str(), _TRUNCATE);
}
