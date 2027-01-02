#include "loopback_recorder.h"

#include <windows.h>
#include <mmdeviceapi.h>
#include <audioclient.h>

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <atomic>
#include <chrono>
#include <cstdio>
#include <memory>
#include <string>
#include <thread>
#include <vector>

using flutter::EncodableMap;
using flutter::EncodableValue;

namespace {

constexpr int kOutRate = 16000;
// KSDATAFORMAT_SUBTYPE_IEEE_FLOAT, definito qui per non dipendere da ksuser.lib
const GUID kFloatFormat = {0x00000003, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};

std::wstring Wide(const std::string& s) {
  if (s.empty()) return std::wstring();
  int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), nullptr, 0);
  std::wstring w(n, 0);
  MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), w.data(), n);
  return w;
}

// File WAV 16 bit mono che si scrive man mano.
class WavWriter {
 public:
  bool Open(const std::wstring& path) {
    if (_wfopen_s(&f_, path.c_str(), L"wb") != 0 || !f_) return false;
    uint8_t header[44] = {0};
    fwrite(header, 1, 44, f_);
    return true;
  }
  void Write(const int16_t* s, size_t n) {
    if (f_ && n) {
      fwrite(s, sizeof(int16_t), n, f_);
      samples_ += n;
    }
  }
  void Close() {
    if (!f_) return;
    uint32_t data = (uint32_t)(samples_ * 2);
    fseek(f_, 0, SEEK_SET);
    auto w32 = [&](uint32_t v) { fwrite(&v, 4, 1, f_); };
    auto w16 = [&](uint16_t v) { fwrite(&v, 2, 1, f_); };
    fwrite("RIFF", 1, 4, f_); w32(36 + data); fwrite("WAVE", 1, 4, f_);
    fwrite("fmt ", 1, 4, f_); w32(16); w16(1); w16(1); w32(kOutRate); w32(kOutRate * 2); w16(2); w16(16);
    fwrite("data", 1, 4, f_); w32(data);
    fclose(f_);
    f_ = nullptr;
  }
  size_t samples() const { return samples_; }

 private:
  FILE* f_ = nullptr;
  size_t samples_ = 0;
};

// Converte un flusso (qualsiasi frequenza/canali, float o int16) in 16 kHz mono.
class Resampler {
 public:
  void Init(int rate) { step_ = (double)rate / kOutRate; }
  void Push(const float* mono, size_t n, std::vector<int16_t>& out) {
    for (size_t i = 0; i < n; i++) {
      acc_ += mono[i];
      cnt_++;
      pos_ += 1.0;
      while (pos_ >= step_) {
        pos_ -= step_;
        float v = cnt_ ? (float)(acc_ / cnt_) : 0.f;
        acc_ = 0;
        cnt_ = 0;
        if (v > 1.f) v = 1.f;
        if (v < -1.f) v = -1.f;
        out.push_back((int16_t)(v * 32767.f));
      }
    }
  }

 private:
  double step_ = 3.0, pos_ = 0.0, acc_ = 0.0;
  int cnt_ = 0;
};

struct Capture {
  std::thread thread;
  std::atomic<bool> stop{false};
  std::atomic<bool> paused{false};
  std::wstring path;
  bool loopback = false;
  std::string error;
  size_t samples = 0;
};

void Run(Capture* c) {
  HRESULT hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  IMMDeviceEnumerator* en = nullptr;
  IMMDevice* dev = nullptr;
  IAudioClient* client = nullptr;
  IAudioCaptureClient* cap = nullptr;
  WAVEFORMATEX* fmt = nullptr;
  WavWriter wav;
  Resampler rs;
  std::vector<int16_t> out;
  std::vector<float> mono;
  auto fail = [&](const char* what) { c->error = what; };
  do {
    if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, __uuidof(IMMDeviceEnumerator), (void**)&en))) { fail("enumeratore audio"); break; }
    if (FAILED(en->GetDefaultAudioEndpoint(c->loopback ? eRender : eCapture, eConsole, &dev))) { fail(c->loopback ? "nessuna uscita audio" : "nessun microfono"); break; }
    if (FAILED(dev->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, (void**)&client))) { fail("attivazione audio"); break; }
    if (FAILED(client->GetMixFormat(&fmt))) { fail("formato audio"); break; }
    DWORD flags = c->loopback ? AUDCLNT_STREAMFLAGS_LOOPBACK : 0;
    if (FAILED(client->Initialize(AUDCLNT_SHAREMODE_SHARED, flags, 10000000, 0, fmt, nullptr))) { fail("avvio cattura"); break; }
    if (FAILED(client->GetService(__uuidof(IAudioCaptureClient), (void**)&cap))) { fail("servizio cattura"); break; }
    if (!wav.Open(c->path)) { fail("file di registrazione"); break; }
    bool isFloat = fmt->wFormatTag == WAVE_FORMAT_IEEE_FLOAT;
    if (fmt->wFormatTag == WAVE_FORMAT_EXTENSIBLE) {
      auto* ex = reinterpret_cast<WAVEFORMATEXTENSIBLE*>(fmt);
      isFloat = IsEqualGUID(ex->SubFormat, kFloatFormat);
    }
    const int ch = fmt->nChannels, bits = fmt->wBitsPerSample;
    rs.Init((int)fmt->nSamplesPerSec);
    client->Start();
    auto t0 = std::chrono::steady_clock::now();
    double pausedSecs = 0;
    bool wasPaused = false;
    auto pauseStart = t0;
    while (!c->stop) {
      Sleep(15);
      // In pausa: butto via quello che arriva e non conto il tempo
      if (c->paused) {
        if (!wasPaused) {
          wasPaused = true;
          pauseStart = std::chrono::steady_clock::now();
        }
        UINT32 pk = 0;
        while (SUCCEEDED(cap->GetNextPacketSize(&pk)) && pk > 0) {
          BYTE* d = nullptr;
          UINT32 fr = 0;
          DWORD f2 = 0;
          if (FAILED(cap->GetBuffer(&d, &fr, &f2, nullptr, nullptr))) break;
          cap->ReleaseBuffer(fr);
        }
        continue;
      }
      if (wasPaused) {
        wasPaused = false;
        pausedSecs += std::chrono::duration<double>(std::chrono::steady_clock::now() - pauseStart).count();
      }
      UINT32 packet = 0;
      while (SUCCEEDED(cap->GetNextPacketSize(&packet)) && packet > 0) {
        BYTE* data = nullptr;
        UINT32 frames = 0;
        DWORD fl = 0;
        if (FAILED(cap->GetBuffer(&data, &frames, &fl, nullptr, nullptr))) break;
        mono.assign(frames, 0.f);
        if (!(fl & AUDCLNT_BUFFERFLAGS_SILENT) && data) {
          for (UINT32 i = 0; i < frames; i++) {
            float sum = 0;
            for (int k = 0; k < ch; k++) {
              if (isFloat && bits == 32) sum += reinterpret_cast<float*>(data)[i * ch + k];
              else if (bits == 16) sum += reinterpret_cast<int16_t*>(data)[i * ch + k] / 32768.f;
              else if (bits == 32) sum += reinterpret_cast<int32_t*>(data)[i * ch + k] / 2147483648.f;
            }
            mono[i] = sum / ch;
          }
        }
        cap->ReleaseBuffer(frames);
        out.clear();
        rs.Push(mono.data(), mono.size(), out);
        wav.Write(out.data(), out.size());
      }
      // Se nessuna app suona, Windows non manda dati: riempio di silenzio
      // così la durata resta uguale al tempo reale (e agli appunti).
      const double secs = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count() - pausedSecs;
      const size_t want = (size_t)(secs * kOutRate);
      if (want > wav.samples() + kOutRate / 5) {
        std::vector<int16_t> zeros(want - wav.samples() - kOutRate / 10, 0);
        wav.Write(zeros.data(), zeros.size());
      }
    }
    client->Stop();
  } while (false);
  c->samples = wav.samples();
  wav.Close();
  if (fmt) CoTaskMemFree(fmt);
  if (cap) cap->Release();
  if (client) client->Release();
  if (dev) dev->Release();
  if (en) en->Release();
  if (SUCCEEDED(hr)) CoUninitialize();
}

std::unique_ptr<Capture> g_sys, g_mic;
std::unique_ptr<flutter::MethodChannel<EncodableValue>> g_channel;

std::string StrArg(const flutter::MethodCall<EncodableValue>& call, const char* key) {
  const auto* m = std::get_if<EncodableMap>(call.arguments());
  if (!m) return "";
  auto it = m->find(EncodableValue(key));
  if (it == m->end()) return "";
  const auto* s = std::get_if<std::string>(&it->second);
  return s ? *s : "";
}

void StopAll() {
  for (auto* c : {g_sys.get(), g_mic.get()}) {
    if (c) {
      c->stop = true;
      if (c->thread.joinable()) c->thread.join();
    }
  }
}

}  // namespace

void RegisterLoopbackRecorder(flutter::BinaryMessenger* messenger) {
  g_channel = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      messenger, "folio/loopback", &flutter::StandardMethodCodec::GetInstance());
  g_channel->SetMethodCallHandler(
      [](const flutter::MethodCall<EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
        const std::string method = call.method_name();
        if (method == "start") {
          StopAll();
          g_sys = std::make_unique<Capture>();
          g_sys->loopback = true;
          g_sys->path = Wide(StrArg(call, "sys"));
          g_sys->thread = std::thread(Run, g_sys.get());
          const std::string mic = StrArg(call, "mic");
          g_mic.reset();
          if (!mic.empty()) {
            g_mic = std::make_unique<Capture>();
            g_mic->path = Wide(mic);
            g_mic->thread = std::thread(Run, g_mic.get());
          }
          return result->Success(EncodableValue(true));
        }
        if (method == "pause" || method == "resume") {
          const bool p = method == "pause";
          for (auto* c : {g_sys.get(), g_mic.get()}) {
            if (c) c->paused = p;
          }
          return result->Success(EncodableValue(true));
        }
        if (method == "stop") {
          StopAll();
          EncodableMap m;
          m[EncodableValue("sysError")] = EncodableValue(g_sys ? g_sys->error : std::string());
          m[EncodableValue("micError")] = EncodableValue(g_mic ? g_mic->error : std::string());
          m[EncodableValue("samples")] = EncodableValue((int64_t)(g_sys ? g_sys->samples : 0));
          return result->Success(EncodableValue(m));
        }
        result->NotImplemented();
      });
}
