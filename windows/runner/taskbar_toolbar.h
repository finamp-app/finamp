#ifndef RUNNER_TASKBAR_TOOLBAR_H_
#define RUNNER_TASKBAR_TOOLBAR_H_

#include <windows.h>
#include <shobjidl.h>
#include <wrl/client.h>

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <memory>
#include <optional>
#include <string>

// Manages the Windows Shell Thumbnail Toolbar (previous / play-pause / next)
// shown in the taskbar hover preview via ITaskbarList3.
class TaskbarToolbar {
 public:
  TaskbarToolbar(HWND hwnd, flutter::BinaryMessenger* messenger);
  ~TaskbarToolbar();

  TaskbarToolbar(const TaskbarToolbar&) = delete;
  TaskbarToolbar& operator=(const TaskbarToolbar&) = delete;

  // Inspects top-level window messages for TaskbarButtonCreated, button clicks
  // (WM_COMMAND / THBN_CLICKED), visibility restoration, DPI changes, and
  // system theme changes. Returns a result only when the message is consumed.
  std::optional<LRESULT> HandleMessage(HWND hwnd, UINT message, WPARAM wparam,
                                       LPARAM lparam) noexcept;

 private:
  struct State {
    bool has_track = false;
    bool is_playing = false;
    std::wstring prev_tooltip = L"Skip to beginning or to previous track";
    std::wstring play_pause_tooltip = L"Toggle playback";
    std::wstring next_tooltip = L"Skip to next track";
  };

  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  void OnTaskbarButtonCreated();
  void ApplyToolbarState(std::optional<UINT> dpi_override = std::nullopt);
  bool EnsureIconsLoaded(std::optional<UINT> dpi_override = std::nullopt);
  void DestroyIcons();
  void BuildThumbButtons(THUMBBUTTON (&buttons)[3]) const;

  HWND hwnd_;
  UINT taskbar_button_created_msg_ = 0;
  bool buttons_added_ = false;
  int loaded_icon_size_ = 0;
  bool loaded_light_theme_ = false;

  HICON prev_icon_ = nullptr;
  HICON play_icon_ = nullptr;
  HICON pause_icon_ = nullptr;
  HICON next_icon_ = nullptr;

  State state_;
  Microsoft::WRL::ComPtr<ITaskbarList3> taskbar_list_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

#endif  // RUNNER_TASKBAR_TOOLBAR_H_
