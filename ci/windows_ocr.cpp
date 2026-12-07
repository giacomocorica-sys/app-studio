#include "windows_ocr.h"

#include <unknwn.h>
#include <windows.h>

#pragma warning(push, 0)
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Graphics.Imaging.h>
#include <winrt/Windows.Media.Ocr.h>
#include <winrt/Windows.Storage.Streams.h>
#include <winrt/Windows.UI.Input.Inking.h>
#include <winrt/Windows.UI.Input.Inking.Analysis.h>
#pragma warning(pop)

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <memory>
#include <string>
#include <thread>
#include <vector>

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;

namespace {

namespace wf = winrt::Windows::Foundation;
namespace wgi = winrt::Windows::Graphics::Imaging;
namespace wmo = winrt::Windows::Media::Ocr;
namespace wss = winrt::Windows::Storage::Streams;
namespace wink = winrt::Windows::UI::Input::Inking;
namespace wana = winrt::Windows::UI::Input::Inking::Analysis;

std::string Narrow(const winrt::hstring& h) { return winrt::to_string(h); }

EncodableValue Box(const std::string& text, const wf::Rect& r) {
  EncodableMap m;
  m[EncodableValue("text")] = EncodableValue(text);
  m[EncodableValue("x")] = EncodableValue((double)r.X);
  m[EncodableValue("y")] = EncodableValue((double)r.Y);
  m[EncodableValue("w")] = EncodableValue((double)r.Width);
  m[EncodableValue("h")] = EncodableValue((double)r.Height);
  return EncodableValue(m);
}

// Righe di testo con le parole e i loro riquadri.
EncodableList Ocr(const std::vector<uint8_t>& png) {
  EncodableList lines;
  wss::InMemoryRandomAccessStream stream;
  wss::DataWriter writer(stream);
  writer.WriteBytes(winrt::array_view<const uint8_t>(png.data(), png.data() + png.size()));
  writer.StoreAsync().get();
  writer.FlushAsync().get();
  writer.DetachStream();
  stream.Seek(0);
  auto decoder = wgi::BitmapDecoder::CreateAsync(stream).get();
  auto bmp = decoder.GetSoftwareBitmapAsync(wgi::BitmapPixelFormat::Bgra8, wgi::BitmapAlphaMode::Premultiplied).get();
  auto engine = wmo::OcrEngine::TryCreateFromUserProfileLanguages();
  if (!engine) return lines;
  auto res = engine.RecognizeAsync(bmp).get();
  for (auto const& line : res.Lines()) {
    EncodableList words;
    float x0 = 1e9f, y0 = 1e9f, x1 = -1e9f, y1 = -1e9f;
    for (auto const& w : line.Words()) {
      auto r = w.BoundingRect();
      x0 = (std::min)(x0, r.X);
      y0 = (std::min)(y0, r.Y);
      x1 = (std::max)(x1, r.X + r.Width);
      y1 = (std::max)(y1, r.Y + r.Height);
      words.push_back(Box(Narrow(w.Text()), r));
    }
    if (words.empty()) continue;
    EncodableMap m = std::get<EncodableMap>(Box(Narrow(line.Text()), wf::Rect{x0, y0, x1 - x0, y1 - y0}));
    m[EncodableValue("words")] = EncodableValue(words);
    lines.push_back(EncodableValue(m));
  }
  return lines;
}

// Scrittura a mano → testo con l'analisi dell'inchiostro di Windows.
std::string Ink(const EncodableList& strokes) {
  wink::InkStrokeBuilder builder;
  wana::InkAnalyzer analyzer;
  int n = 0;
  for (auto const& sv : strokes) {
    const auto* xy = std::get_if<std::vector<double>>(&sv);
    if (!xy || xy->size() < 4) continue;
    std::vector<wf::Point> pts;
    for (size_t i = 0; i + 1 < xy->size(); i += 2) pts.push_back(wf::Point{(float)(*xy)[i], (float)(*xy)[i + 1]});
    auto stroke = builder.CreateStroke(winrt::single_threaded_vector<wf::Point>(std::move(pts)));
    analyzer.AddDataForStroke(stroke);
    n++;
  }
  if (n == 0) return std::string();
  analyzer.AnalyzeAsync().get();
  return Narrow(analyzer.AnalysisRoot().RecognizedText());
}

std::unique_ptr<flutter::MethodChannel<EncodableValue>> g_channel;

const EncodableValue* Arg(const flutter::MethodCall<EncodableValue>& call, const char* key) {
  const auto* m = std::get_if<EncodableMap>(call.arguments());
  if (!m) return nullptr;
  auto it = m->find(EncodableValue(std::string(key)));
  return it == m->end() ? nullptr : &it->second;
}

}  // namespace

void RegisterWindowsOcr(flutter::BinaryMessenger* messenger) {
  g_channel = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      messenger, "folio/ocr", &flutter::StandardMethodCodec::GetInstance());
  g_channel->SetMethodCallHandler(
      [](const flutter::MethodCall<EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
        const std::string method = call.method_name();
        if (method != "ocr" && method != "ink") return result->NotImplemented();
        EncodableValue out;
        std::string err;
        // Le API WinRT asincrone non si possono attendere sul thread dell'interfaccia:
        // il lavoro gira su un thread a parte (di solito pochi decimi di secondo).
        std::thread worker([&]() {
          try {
            winrt::init_apartment(winrt::apartment_type::multi_threaded);
            if (method == "ocr") {
              const auto* v = Arg(call, "png");
              const auto* png = v ? std::get_if<std::vector<uint8_t>>(v) : nullptr;
              out = png ? EncodableValue(Ocr(*png)) : EncodableValue(EncodableList());
            } else {
              const auto* v = Arg(call, "strokes");
              const auto* list = v ? std::get_if<EncodableList>(v) : nullptr;
              out = EncodableValue(list ? Ink(*list) : std::string());
            }
          } catch (winrt::hresult_error const& e) {
            err = winrt::to_string(e.message());
          } catch (...) {
            err = "errore sconosciuto";
          }
          winrt::uninit_apartment();
        });
        worker.join();
        if (!err.empty()) return result->Error("ocr", err);
        result->Success(out);
      });
}
