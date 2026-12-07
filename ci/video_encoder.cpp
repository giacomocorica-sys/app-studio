#include "video_encoder.h"

#include <windows.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <mferror.h>
#include <wrl/client.h>

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <memory>
#include <string>
#include <vector>

using Microsoft::WRL::ComPtr;
using flutter::EncodableMap;
using flutter::EncodableValue;

namespace {

std::wstring Widen(const std::string& s) {
  if (s.empty()) return std::wstring();
  int n = MultiByteToWideChar(CP_UTF8, 0, s.c_str(), (int)s.size(), nullptr, 0);
  std::wstring w(n, 0);
  MultiByteToWideChar(CP_UTF8, 0, s.c_str(), (int)s.size(), &w[0], n);
  return w;
}

const EncodableValue* Arg(const EncodableMap& m, const char* key) {
  auto it = m.find(EncodableValue(std::string(key)));
  if (it == m.end() || it->second.IsNull()) return nullptr;
  return &it->second;
}

int64_t ArgInt(const EncodableMap& m, const char* key) {
  const EncodableValue* v = Arg(m, key);
  if (!v) return 0;
  if (std::holds_alternative<int32_t>(*v)) return std::get<int32_t>(*v);
  if (std::holds_alternative<int64_t>(*v)) return std::get<int64_t>(*v);
  return 0;
}

class Encoder {
 public:
  ~Encoder() { Close(); }

  HRESULT Start(const std::wstring& path, int w, int h, int bitrate, const std::wstring& audio) {
    w_ = w;
    h_ = h;
    HRESULT hr = MFStartup(MF_VERSION);
    if (FAILED(hr)) return hr;
    started_mf_ = true;
    ComPtr<IMFAttributes> attrs;
    MFCreateAttributes(&attrs, 1);
    attrs->SetUINT32(MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS, TRUE);
    hr = MFCreateSinkWriterFromURL(path.c_str(), nullptr, attrs.Get(), &writer_);
    if (FAILED(hr)) return hr;

    ComPtr<IMFMediaType> out;
    MFCreateMediaType(&out);
    out->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
    out->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_H264);
    out->SetUINT32(MF_MT_AVG_BITRATE, (UINT32)bitrate);
    out->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
    MFSetAttributeSize(out.Get(), MF_MT_FRAME_SIZE, w, h);
    MFSetAttributeRatio(out.Get(), MF_MT_FRAME_RATE, 30, 1);
    MFSetAttributeRatio(out.Get(), MF_MT_PIXEL_ASPECT_RATIO, 1, 1);
    hr = writer_->AddStream(out.Get(), &video_);
    if (FAILED(hr)) return hr;

    ComPtr<IMFMediaType> in;
    MFCreateMediaType(&in);
    in->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
    in->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_RGB32);
    in->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
    in->SetUINT32(MF_MT_DEFAULT_STRIDE, (UINT32)(w * 4));
    MFSetAttributeSize(in.Get(), MF_MT_FRAME_SIZE, w, h);
    MFSetAttributeRatio(in.Get(), MF_MT_FRAME_RATE, 30, 1);
    MFSetAttributeRatio(in.Get(), MF_MT_PIXEL_ASPECT_RATIO, 1, 1);
    hr = writer_->SetInputMediaType(video_, in.Get(), nullptr);
    if (FAILED(hr)) return hr;

    if (!audio.empty() && GetFileAttributesW(audio.c_str()) != INVALID_FILE_ATTRIBUTES) SetupAudio(audio);

    hr = writer_->BeginWriting();
    if (FAILED(hr)) return hr;
    last_.assign((size_t)w * h * 4, 255);
    return S_OK;
  }

  HRESULT Frame(const std::vector<uint8_t>* rgba, int64_t pts_ms) {
    if (rgba && rgba->size() >= last_.size()) {
      const uint8_t* s = rgba->data();
      uint8_t* d = last_.data();
      for (size_t i = 0; i < last_.size(); i += 4) {
        d[i] = s[i + 2];
        d[i + 1] = s[i + 1];
        d[i + 2] = s[i];
        d[i + 3] = 255;
      }
    }
    LONGLONG pts = pts_ms * 10000;
    if (pending_pts_ >= 0 && pts <= pending_pts_) pts = pending_pts_ + 10000;
    HRESULT hr = S_OK;
    if (pending_pts_ >= 0) hr = WritePending(pts);
    pending_ = last_;
    pending_pts_ = pts;
    return hr;
  }

  HRESULT Finish(int64_t end_ms) {
    LONGLONG end = end_ms * 10000;
    if (pending_pts_ >= 0) {
      if (end <= pending_pts_) end = pending_pts_ + 10000;
      WritePending(end);
      pending_pts_ = -1;
    }
    PumpAudio(end + 5000000);
    HRESULT hr = writer_ ? writer_->Finalize() : E_FAIL;
    writer_.Reset();
    reader_.Reset();
    return hr;
  }

  void Close() {
    writer_.Reset();
    reader_.Reset();
    if (started_mf_) {
      MFShutdown();
      started_mf_ = false;
    }
  }

 private:
  void SetupAudio(const std::wstring& audio) {
    if (FAILED(MFCreateSourceReaderFromURL(audio.c_str(), nullptr, &reader_))) return;
    ComPtr<IMFMediaType> pcm;
    MFCreateMediaType(&pcm);
    pcm->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio);
    pcm->SetGUID(MF_MT_SUBTYPE, MFAudioFormat_PCM);
    pcm->SetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, 16);
    if (FAILED(reader_->SetCurrentMediaType((DWORD)MF_SOURCE_READER_FIRST_AUDIO_STREAM, nullptr, pcm.Get()))) {
      reader_.Reset();
      return;
    }
    ComPtr<IMFMediaType> cur;
    reader_->GetCurrentMediaType((DWORD)MF_SOURCE_READER_FIRST_AUDIO_STREAM, &cur);
    UINT32 ch = MFGetAttributeUINT32(cur.Get(), MF_MT_AUDIO_NUM_CHANNELS, 2);
    UINT32 sr = MFGetAttributeUINT32(cur.Get(), MF_MT_AUDIO_SAMPLES_PER_SECOND, 44100);
    if (ch > 2) ch = 2;
    if (sr != 44100 && sr != 48000) {
      reader_.Reset();
      return;
    }
    ComPtr<IMFMediaType> aac;
    MFCreateMediaType(&aac);
    aac->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio);
    aac->SetGUID(MF_MT_SUBTYPE, MFAudioFormat_AAC);
    aac->SetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, 16);
    aac->SetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, sr);
    aac->SetUINT32(MF_MT_AUDIO_NUM_CHANNELS, ch);
    aac->SetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND, 16000);
    if (FAILED(writer_->AddStream(aac.Get(), &audio_)) || FAILED(writer_->SetInputMediaType(audio_, cur.Get(), nullptr))) {
      reader_.Reset();
      return;
    }
    has_audio_ = true;
  }

  // Scrive l'audio fino al tempo indicato (in unità da 100 ns).
  void PumpAudio(LONGLONG until) {
    if (!has_audio_ || !reader_ || audio_done_) return;
    while (audio_ts_ <= until) {
      DWORD idx = 0, flags = 0;
      LONGLONG ts = 0;
      ComPtr<IMFSample> s;
      if (FAILED(reader_->ReadSample((DWORD)MF_SOURCE_READER_FIRST_AUDIO_STREAM, 0, &idx, &flags, &ts, &s))) {
        audio_done_ = true;
        return;
      }
      if (flags & MF_SOURCE_READERF_ENDOFSTREAM) {
        audio_done_ = true;
        return;
      }
      if (s) {
        writer_->WriteSample(audio_, s.Get());
        audio_ts_ = ts;
      }
    }
  }

  HRESULT WritePending(LONGLONG next) {
    PumpAudio(pending_pts_);
    const DWORD size = (DWORD)pending_.size();
    ComPtr<IMFMediaBuffer> buf;
    HRESULT hr = MFCreateMemoryBuffer(size, &buf);
    if (FAILED(hr)) return hr;
    BYTE* p = nullptr;
    buf->Lock(&p, nullptr, nullptr);
    memcpy(p, pending_.data(), size);
    buf->Unlock();
    buf->SetCurrentLength(size);
    ComPtr<IMFSample> sample;
    MFCreateSample(&sample);
    sample->AddBuffer(buf.Get());
    sample->SetSampleTime(pending_pts_);
    sample->SetSampleDuration(next - pending_pts_);
    return writer_->WriteSample(video_, sample.Get());
  }

  int w_ = 0, h_ = 0;
  bool started_mf_ = false, has_audio_ = false, audio_done_ = false;
  ComPtr<IMFSinkWriter> writer_;
  ComPtr<IMFSourceReader> reader_;
  DWORD video_ = 0, audio_ = 0;
  LONGLONG audio_ts_ = 0;
  std::vector<uint8_t> last_, pending_;
  LONGLONG pending_pts_ = -1;
};

std::unique_ptr<flutter::MethodChannel<EncodableValue>> g_channel;
std::unique_ptr<Encoder> g_encoder;

}  // namespace

void RegisterVideoEncoder(flutter::BinaryMessenger* messenger) {
  g_channel = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      messenger, "folio/video", &flutter::StandardMethodCodec::GetInstance());
  g_channel->SetMethodCallHandler(
      [](const flutter::MethodCall<EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
        const EncodableMap empty;
        const auto* map = std::get_if<EncodableMap>(call.arguments());
        const EncodableMap& m = map ? *map : empty;
        const std::string& method = call.method_name();
        if (method == "start") {
          g_encoder = std::make_unique<Encoder>();
          const EncodableValue* a = Arg(m, "audio");
          std::wstring audio = a ? Widen(std::get<std::string>(*a)) : std::wstring();
          const EncodableValue* p = Arg(m, "path");
          HRESULT hr = g_encoder->Start(Widen(p ? std::get<std::string>(*p) : std::string()), (int)ArgInt(m, "w"),
                                        (int)ArgInt(m, "h"), (int)ArgInt(m, "bitrate"), audio);
          if (FAILED(hr)) {
            g_encoder.reset();
            result->Error("video", "Avvio del video non riuscito (" + std::to_string((long)hr) + ")");
          } else {
            result->Success(EncodableValue(true));
          }
        } else if (method == "frame") {
          if (!g_encoder) return result->Error("video", "Nessun video in corso");
          const EncodableValue* v = Arg(m, "rgba");
          const std::vector<uint8_t>* rgba = v ? std::get_if<std::vector<uint8_t>>(v) : nullptr;
          HRESULT hr = g_encoder->Frame(rgba, ArgInt(m, "pts"));
          if (FAILED(hr)) {
            g_encoder.reset();
            return result->Error("video", "Scrittura del video non riuscita (" + std::to_string((long)hr) + ")");
          }
          result->Success(EncodableValue(true));
        } else if (method == "finish") {
          if (!g_encoder) return result->Error("video", "Nessun video in corso");
          HRESULT hr = g_encoder->Finish(ArgInt(m, "end"));
          g_encoder.reset();
          if (FAILED(hr)) return result->Error("video", "Chiusura del video non riuscita (" + std::to_string((long)hr) + ")");
          result->Success(EncodableValue(true));
        } else if (method == "cancel") {
          g_encoder.reset();
          result->Success(EncodableValue(true));
        } else {
          result->NotImplemented();
        }
      });
}
