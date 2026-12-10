#include "yappa_noise_suppressor.h"

#include <cmath>
#include <cstring>
#include <string>
#include <vector>

#if defined(_WIN32)
#include <windows.h>
#else
#include <dlfcn.h>
#endif

namespace flutter_webrtc_plugin {

namespace {

// WebRTC's float capture buffers hold samples in the 16-bit integer range.
constexpr float kFullScale = 32768.0f;
constexpr int kModelSampleRateHz = 48000;
constexpr uint32_t kAbiVersion = 1;
// Process() is always handed 10 ms of audio, whatever the sample rate.
constexpr float kFramesPerSecond = 100.0f;
constexpr float kGateFadeSeconds = 0.005f;
constexpr float kMaxInputGain = 4.0f;
// The limiter leaves everything below about -2.5 dBFS alone.
constexpr float kLimiterKnee = 0.75f * kFullScale;
constexpr float kLimiterRoom = kFullScale - 1.0f - kLimiterKnee;

#if defined(_WIN32)
using LibraryHandle = HMODULE;

LibraryHandle OpenDenoiseLibrary() {
  // Only from the application's own directory, never the search path.
  return LoadLibraryExW(L"yappa_denoise.dll", nullptr,
                        LOAD_LIBRARY_SEARCH_APPLICATION_DIR);
}

void* FindSymbol(LibraryHandle library, const char* name) {
  return reinterpret_cast<void*>(GetProcAddress(library, name));
}
#else
using LibraryHandle = void*;

LibraryHandle OpenDenoiseLibrary() {
  // The library is bundled next to this plugin (bundle/lib). Resolve that
  // directory explicitly: dlopen does not search it for a bare name.
  Dl_info info;
  if (dladdr(reinterpret_cast<void*>(&OpenDenoiseLibrary), &info) != 0 &&
      info.dli_fname != nullptr) {
    std::string path(info.dli_fname);
    const size_t slash = path.find_last_of('/');
    if (slash != std::string::npos) {
      path.resize(slash + 1);
      path += "libyappa_denoise.so";
      if (LibraryHandle handle = dlopen(path.c_str(), RTLD_NOW | RTLD_LOCAL)) {
        return handle;
      }
    }
  }
  return dlopen("libyappa_denoise.so", RTLD_NOW | RTLD_LOCAL);
}

void* FindSymbol(LibraryHandle library, const char* name) {
  return dlsym(library, name);
}
#endif

template <typename T>
bool Bind(LibraryHandle library, const char* name, T* out) {
  void* symbol = FindSymbol(library, name);
  if (symbol == nullptr) {
    return false;
  }
  std::memcpy(out, &symbol, sizeof(symbol));
  return true;
}

}  // namespace

YappaNoiseSuppressor* YappaNoiseSuppressor::Instance() {
  static YappaNoiseSuppressor* instance = new YappaNoiseSuppressor();
  return instance;
}

bool YappaNoiseSuppressor::EnsureLoaded() {
  std::lock_guard<std::mutex> lock(load_mutex_);
  if (load_attempted_) {
    return denoiser_.load() != nullptr;
  }
  load_attempted_ = true;

  LibraryHandle library = OpenDenoiseLibrary();
  if (!library) {
    return false;
  }
  uint32_t (*abi_version)() = nullptr;
  Api api;
  if (!Bind(library, "yappa_denoise_abi_version", &abi_version) ||
      abi_version() != kAbiVersion ||
      !Bind(library, "yappa_denoise_create", &api.create) ||
      !Bind(library, "yappa_denoise_frame_size", &api.frame_size) ||
      !Bind(library, "yappa_denoise_delay_samples", &api.delay_samples) ||
      !Bind(library, "yappa_denoise_set_attenuation_limit_db",
            &api.set_attenuation_limit_db) ||
      !Bind(library, "yappa_denoise_process", &api.process)) {
    return false;
  }
  void* denoiser = api.create();
  if (denoiser == nullptr) {
    return false;
  }
  api_ = api;
  frame_size_.store(static_cast<int>(api.frame_size(denoiser)));
  delay_samples_.store(static_cast<int>(api.delay_samples(denoiser)));
  // Published last: the audio thread uses api_ only once it sees the pointer.
  denoiser_.store(denoiser);
  return true;
}

YappaNoiseSuppressor::Status YappaNoiseSuppressor::Configure(
    bool enabled,
    float attenuation_limit_db) {
  if (!(attenuation_limit_db > 0.0f)) {
    attenuation_limit_db = 100.0f;
  }
  attenuation_limit_db_.store(attenuation_limit_db);
  enabled_.store(enabled && EnsureLoaded());
  return GetStatus();
}

YappaNoiseSuppressor::Status YappaNoiseSuppressor::GetStatus() const {
  Status status;
  status.available = denoiser_.load() != nullptr;
  status.enabled = enabled_.load();
  status.sample_rate_hz = sample_rate_hz_.load();
  status.delay_ms = delay_samples_.load() * 1000 / kModelSampleRateHz;
  status.processed_frames = processed_frames_.load();
  status.bypassed_frames = bypassed_frames_.load();
  status.failed_frames = failed_frames_.load();
  return status;
}

void YappaNoiseSuppressor::Initialize(int sample_rate_hz, int num_channels) {
  (void)num_channels;
  sample_rate_hz_.store(sample_rate_hz);
}

void YappaNoiseSuppressor::Reset(int new_rate) {
  sample_rate_hz_.store(new_rate);
}

void YappaNoiseSuppressor::Release() {}

void YappaNoiseSuppressor::SetGateOpen(bool open) {
  gate_open_.store(open);
}

void YappaNoiseSuppressor::Process(int num_bands,
                                   int num_frames,
                                   int buffer_size,
                                   float* buffer) {
  (void)num_bands;
  (void)buffer_size;
  if (buffer == nullptr || num_frames <= 0) {
    return;
  }
  Denoise(num_frames, buffer);
  ApplyGain(num_frames, buffer);
  // After the model, so its 30 ms of lookahead also works as pre-roll: the
  // gate opens on audio from slightly before the level crossed the
  // threshold.
  ApplyGate(num_frames, buffer);
}

void YappaNoiseSuppressor::SetInputGain(float gain) {
  if (!(gain >= 0.0f)) {
    gain = 1.0f;
  }
  input_gain_.store(gain > kMaxInputGain ? kMaxInputGain : gain);
}

void YappaNoiseSuppressor::ApplyGain(int num_frames, float* buffer) {
  const float target = input_gain_.load(std::memory_order_relaxed);
  if (target == 1.0f && applied_input_gain_ == 1.0f) {
    return;
  }
  // Glide to a new setting across the frame, so dragging the slider during
  // a call does not crackle.
  float gain = applied_input_gain_;
  const float step = (target - gain) / static_cast<float>(num_frames);
  for (int i = 0; i < num_frames; ++i) {
    gain += step;
    float sample = buffer[i] * gain;
    // Above the knee, bend towards full scale instead of clipping flat.
    const float magnitude = std::fabs(sample);
    if (magnitude > kLimiterKnee) {
      const float over = (magnitude - kLimiterKnee) / kLimiterRoom;
      const float limited = kLimiterKnee + kLimiterRoom * std::tanh(over);
      sample = sample < 0.0f ? -limited : limited;
    }
    buffer[i] = sample;
  }
  applied_input_gain_ = target;
}

void YappaNoiseSuppressor::ApplyGate(int num_frames, float* buffer) {
  const float target =
      gate_open_.load(std::memory_order_relaxed) ? 1.0f : 0.0f;
  if (gate_gain_ == target) {
    if (target == 0.0f) {
      std::memset(buffer, 0, sizeof(float) * static_cast<size_t>(num_frames));
    }
    return;
  }
  // A 5 ms linear fade, so opening and closing never clicks.
  const float step = 1.0f / (kGateFadeSeconds * static_cast<float>(num_frames) *
                             kFramesPerSecond);
  float gain = gate_gain_;
  for (int i = 0; i < num_frames; ++i) {
    if (gain < target) {
      gain = gain + step > target ? target : gain + step;
    } else if (gain > target) {
      gain = gain - step < target ? target : gain - step;
    }
    buffer[i] *= gain;
  }
  gate_gain_ = gain;
}

void YappaNoiseSuppressor::Denoise(int num_frames, float* buffer) {
  if (!enabled_.load(std::memory_order_relaxed)) {
    running_ = false;
    return;
  }
  void* denoiser = denoiser_.load(std::memory_order_acquire);
  const int frame_size = frame_size_.load(std::memory_order_relaxed);
  if (denoiser == nullptr || broken_ || num_frames != frame_size) {
    // Not 10 ms at 48 kHz, or the model failed earlier: leave the audio as
    // WebRTC produced it.
    running_ = false;
    bypassed_frames_.fetch_add(1, std::memory_order_relaxed);
    return;
  }

  const float limit = attenuation_limit_db_.load(std::memory_order_relaxed);
  if (!running_ || limit != applied_attenuation_limit_db_) {
    api_.set_attenuation_limit_db(denoiser, limit);
    applied_attenuation_limit_db_ = limit;
  }
  if (!running_) {
    // The model still holds the last frames from before it was switched off.
    // Push silence through so they are not played into this call.
    std::vector<float> silence(static_cast<size_t>(frame_size), 0.0f);
    const int flush_frames = delay_samples_.load() / frame_size + 2;
    for (int i = 0; i < flush_frames; ++i) {
      api_.process(denoiser, silence.data(),
                   static_cast<uint32_t>(frame_size), kFullScale);
    }
    running_ = true;
  }

  if (api_.process(denoiser, buffer, static_cast<uint32_t>(num_frames),
                   kFullScale) != 0) {
    // Keep the call audible rather than risk a stream of bad frames.
    broken_ = true;
    failed_frames_.fetch_add(1, std::memory_order_relaxed);
    return;
  }
  processed_frames_.fetch_add(1, std::memory_order_relaxed);
}

}  // namespace flutter_webrtc_plugin
