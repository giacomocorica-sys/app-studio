#include "present_window.h"

#include <vector>

namespace {
BOOL CALLBACK CollectMonitor(HMONITOR m, HDC, LPRECT, LPARAM p) {
  reinterpret_cast<std::vector<HMONITOR>*>(p)->push_back(m);
  return TRUE;
}
}  // namespace

void FolioFullscreenOnSecondMonitor(HWND hwnd) {
  if (!hwnd) return;
  std::vector<HMONITOR> mons;
  EnumDisplayMonitors(nullptr, nullptr, CollectMonitor, reinterpret_cast<LPARAM>(&mons));
  if (mons.empty()) return;
  HMONITOR target = mons[0];
  for (HMONITOR m : mons) {
    MONITORINFO mi{};
    mi.cbSize = sizeof(mi);
    if (GetMonitorInfo(m, &mi) && !(mi.dwFlags & MONITORINFOF_PRIMARY)) {
      target = m;
      break;
    }
  }
  MONITORINFO mi{};
  mi.cbSize = sizeof(mi);
  if (!GetMonitorInfo(target, &mi)) return;
  const RECT r = mi.rcMonitor;
  SetWindowLongPtr(hwnd, GWL_STYLE, WS_POPUP | WS_VISIBLE);
  SetWindowPos(hwnd, HWND_TOP, r.left, r.top, r.right - r.left, r.bottom - r.top, SWP_FRAMECHANGED | SWP_SHOWWINDOW);
}
