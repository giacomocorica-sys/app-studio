#include "window_tools.h"

#include <windows.h>
#include <dwmapi.h>

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <memory>
#include <string>
#include <vector>

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;

namespace {

std::unique_ptr<flutter::MethodChannel<EncodableValue>> g_channel;

std::string Utf8(const std::wstring& w) {
  if (w.empty()) return "";
  int n = WideCharToMultiByte(CP_UTF8, 0, w.c_str(), (int)w.size(), nullptr, 0, nullptr, nullptr);
  std::string s(n, 0);
  WideCharToMultiByte(CP_UTF8, 0, w.c_str(), (int)w.size(), &s[0], n, nullptr, nullptr);
  return s;
}

HWND Mine() {
  // la finestra principale di Folio (stesso processo)
  struct Ctx { DWORD pid; HWND found; } c{GetCurrentProcessId(), nullptr};
  EnumWindows(
      [](HWND h, LPARAM p) -> BOOL {
        auto* c = reinterpret_cast<Ctx*>(p);
        DWORD pid = 0;
        GetWindowThreadProcessId(h, &pid);
        if (pid == c->pid && IsWindowVisible(h) && GetWindow(h, GW_OWNER) == nullptr) {
          c->found = h;
          return FALSE;
        }
        return TRUE;
      },
      reinterpret_cast<LPARAM>(&c));
  return c.found;
}

bool Cloaked(HWND h) {
  int cloaked = 0;
  DwmGetWindowAttribute(h, DWMWA_CLOAKED, &cloaked, sizeof(cloaked));
  return cloaked != 0;
}

// Elenco delle finestre visibili (titolo, handle) escluso Folio.
EncodableList ListWindows() {
  struct Ctx { DWORD pid; EncodableList out; } c{GetCurrentProcessId(), {}};
  EnumWindows(
      [](HWND h, LPARAM p) -> BOOL {
        auto* c = reinterpret_cast<Ctx*>(p);
        if (!IsWindowVisible(h) || GetWindow(h, GW_OWNER) != nullptr || Cloaked(h)) return TRUE;
        DWORD pid = 0;
        GetWindowThreadProcessId(h, &pid);
        if (pid == c->pid) return TRUE;
        wchar_t t[512];
        int n = GetWindowTextW(h, t, 512);
        if (n <= 0) return TRUE;
        RECT r;
        GetWindowRect(h, &r);
        if (r.right - r.left < 200 || r.bottom - r.top < 150) return TRUE;
        EncodableMap m;
        m[EncodableValue("id")] = EncodableValue((int64_t)(intptr_t)h);
        m[EncodableValue("title")] = EncodableValue(Utf8(std::wstring(t, n)));
        m[EncodableValue("min")] = EncodableValue((bool)IsIconic(h));
        c->out.push_back(EncodableValue(m));
        return TRUE;
      },
      reinterpret_cast<LPARAM>(&c));
  return c.out;
}

// Affianca: la chiamata a sinistra (share della larghezza), Folio a destra.
bool Tile(HWND call, double share) {
  HWND me = Mine();
  if (!me || !IsWindow(call)) return false;
  HMONITOR mon = MonitorFromWindow(me, MONITOR_DEFAULTTONEAREST);
  MONITORINFO mi{sizeof(mi)};
  GetMonitorInfoW(mon, &mi);
  const RECT w = mi.rcWork;
  const int W = w.right - w.left, H = w.bottom - w.top;
  const int left = (int)(W * share);
  ShowWindow(call, SW_RESTORE);
  ShowWindow(me, SW_RESTORE);
  SetWindowPos(call, HWND_TOP, w.left, w.top, left, H, SWP_SHOWWINDOW);
  SetWindowPos(me, HWND_TOP, w.left + left, w.top, W - left, H, SWP_SHOWWINDOW);
  SetForegroundWindow(me);
  return true;
}

bool Topmost(bool on) {
  HWND me = Mine();
  if (!me) return false;
  return SetWindowPos(me, on ? HWND_TOPMOST : HWND_NOTOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE) != 0;
}

// Cattura la finestra (anche se coperta) come BMP 32 bit; Dart la decodifica.
std::vector<uint8_t> Capture(HWND h) {
  std::vector<uint8_t> out;
  if (!IsWindow(h) || IsIconic(h)) return out;
  RECT r;
  GetClientRect(h, &r);
  const int w = r.right - r.left, hgt = r.bottom - r.top;
  if (w <= 0 || hgt <= 0) return out;
  HDC screen = GetDC(nullptr);
  HDC mem = CreateCompatibleDC(screen);
  BITMAPINFO bi{};
  bi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  bi.bmiHeader.biWidth = w;
  bi.bmiHeader.biHeight = -hgt;  // dall'alto in basso
  bi.bmiHeader.biPlanes = 1;
  bi.bmiHeader.biBitCount = 32;
  bi.bmiHeader.biCompression = BI_RGB;
  void* bits = nullptr;
  HBITMAP bmp = CreateDIBSection(screen, &bi, DIB_RGB_COLORS, &bits, nullptr, 0);
  HGDIOBJ old = SelectObject(mem, bmp);
  // PW_RENDERFULLCONTENT (2): funziona anche con i browser che disegnano con la GPU
  BOOL ok = PrintWindow(h, mem, PW_CLIENTONLY | 2);
  if (!ok) {
    POINT p{0, 0};
    ClientToScreen(h, &p);
    BitBlt(mem, 0, 0, w, hgt, screen, p.x, p.y, SRCCOPY);
  }
  GdiFlush();
  const size_t px = (size_t)w * hgt * 4;
  BITMAPFILEHEADER fh{};
  fh.bfType = 0x4D42;
  fh.bfOffBits = sizeof(BITMAPFILEHEADER) + sizeof(BITMAPINFOHEADER);
  fh.bfSize = (DWORD)(fh.bfOffBits + px);
  out.resize(fh.bfSize);
  memcpy(out.data(), &fh, sizeof(fh));
  memcpy(out.data() + sizeof(fh), &bi.bmiHeader, sizeof(BITMAPINFOHEADER));
  uint8_t* dst = out.data() + fh.bfOffBits;
  const uint8_t* src = static_cast<const uint8_t*>(bits);
  for (size_t i = 0; i < px; i += 4) {  // alfa pieno: alcune finestre lo lasciano a 0
    dst[i] = src[i];
    dst[i + 1] = src[i + 1];
    dst[i + 2] = src[i + 2];
    dst[i + 3] = 255;
  }
  SelectObject(mem, old);
  DeleteObject(bmp);
  DeleteDC(mem);
  ReleaseDC(nullptr, screen);
  return out;
}

// F11: schermo intero sul monitor di Folio, poi torna com'era.
WINDOWPLACEMENT g_prev{sizeof(g_prev)};
LONG g_prevStyle = 0;
bool g_full = false;

bool ToggleFullscreen() {
  HWND me = Mine();
  if (!me) return false;
  if (!g_full) {
    g_prevStyle = GetWindowLong(me, GWL_STYLE);
    GetWindowPlacement(me, &g_prev);
    MONITORINFO mi{sizeof(mi)};
    GetMonitorInfoW(MonitorFromWindow(me, MONITOR_DEFAULTTONEAREST), &mi);
    SetWindowLong(me, GWL_STYLE, g_prevStyle & ~WS_OVERLAPPEDWINDOW);
    SetWindowPos(me, HWND_TOP, mi.rcMonitor.left, mi.rcMonitor.top, mi.rcMonitor.right - mi.rcMonitor.left,
                 mi.rcMonitor.bottom - mi.rcMonitor.top, SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
    g_full = true;
  } else {
    SetWindowLong(me, GWL_STYLE, g_prevStyle);
    SetWindowPlacement(me, &g_prev);
    SetWindowPos(me, nullptr, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
    g_full = false;
  }
  return g_full;
}

int64_t IntArg(const flutter::MethodCall<EncodableValue>& call, const char* key) {
  const auto* m = std::get_if<EncodableMap>(call.arguments());
  if (!m) return 0;
  auto it = m->find(EncodableValue(key));
  if (it == m->end()) return 0;
  if (const auto* a = std::get_if<int64_t>(&it->second)) return *a;
  if (const auto* b = std::get_if<int32_t>(&it->second)) return *b;
  return 0;
}

double DblArg(const flutter::MethodCall<EncodableValue>& call, const char* key, double def) {
  const auto* m = std::get_if<EncodableMap>(call.arguments());
  if (!m) return def;
  auto it = m->find(EncodableValue(key));
  if (it == m->end()) return def;
  if (const auto* d = std::get_if<double>(&it->second)) return *d;
  return def;
}

bool BoolArg(const flutter::MethodCall<EncodableValue>& call, const char* key) {
  const auto* m = std::get_if<EncodableMap>(call.arguments());
  if (!m) return false;
  auto it = m->find(EncodableValue(key));
  if (it == m->end()) return false;
  if (const auto* b = std::get_if<bool>(&it->second)) return *b;
  return false;
}

}  // namespace

void RegisterWindowTools(flutter::BinaryMessenger* messenger) {
  g_channel = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      messenger, "folio/windows", &flutter::StandardMethodCodec::GetInstance());
  g_channel->SetMethodCallHandler(
      [](const flutter::MethodCall<EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
        const std::string m = call.method_name();
        if (m == "list") return result->Success(EncodableValue(ListWindows()));
        if (m == "tile") {
          return result->Success(EncodableValue(Tile((HWND)(intptr_t)IntArg(call, "id"), DblArg(call, "share", 0.6))));
        }
        if (m == "fullscreen") return result->Success(EncodableValue(ToggleFullscreen()));
        if (m == "topmost") return result->Success(EncodableValue(Topmost(BoolArg(call, "on"))));
        if (m == "capture") {
          auto bytes = Capture((HWND)(intptr_t)IntArg(call, "id"));
          if (bytes.empty()) return result->Success();
          return result->Success(EncodableValue(bytes));
        }
        result->NotImplemented();
      });
}
