#include "yappa_noise_suppressor.h"

#include <algorithm>
#include <chrono>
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
constexpr uint32_t kAbiVersion = 2;
// Process() is always handed 10 ms of audio, whatever the sample rate.
constexpr float kFramesPerSecond = 100.0f;
constexpr float kGateFadeSeconds = 0.005f;
constexpr float kMaxInputGain = 4.0f;
// The limiter leaves everything below about -2.5 dBFS alone.
constexpr float kLimiterKnee = 0.75f * kFullScale;
constexpr float kLimiterRoom = kFullScale - 1.0f - kLimiterKnee;
// A model is set aside when more than this many of the last
// kOverloadWindowFrames frames were late: it cannot keep up on this machine.
// The best model gives way to the light one; when the light one cannot keep
// up either, an uncleaned microphone beats a stuttering one.
constexpr int kOverloadWindowFrames = 200;
constexpr int kOverloadLateFrames = 20;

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
      !Bind(library, "yappa_denoise_process", &api.process) ||
      !Bind(library, "yappa_denoise_set_model", &api.set_model)) {
    return false;
  }
  void* denoiser = api.create();
  if (denoiser == nullptr) {
    return false;
  }
  api_ = api;
  const int frame_size = static_cast<int>(api.frame_size(denoiser));
  frame_size_.store(frame_size);
  delay_samples_.store(static_cast<int>(api.delay_samples(denoiser)));
  slots_.assign(static_cast<size_t>(kSlots) * static_cast<size_t>(frame_size),
                0.0f);
  model_thread_ = std::thread([this] { ModelThread(); });
  // The instance lives as long as the process.
  model_thread_.detach();
  // Published last: the audio thread uses api_ and the slots only once it
  // sees the pointer.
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
  if (enabled) {
    // A new chance after a model was set aside for falling behind. Takes
    // effect at the start of the next run.
    overloaded_.store(false);
    wanted_model_.store(kModelBest);
  }
  enabled_.store(enabled && EnsureLoaded());
  return GetStatus();
}

YappaNoiseSuppressor::Status YappaNoiseSuppressor::GetStatus() {
  Status status;
  status.available = denoiser_.load() != nullptr;
  status.enabled = enabled_.load();
  status.sample_rate_hz = sample_rate_hz_.load();
  status.delay_ms = delay_samples_.load() * 1000 / kModelSampleRateHz +
                    kCushionFrames * 10;
  status.processed_frames = processed_frames_.load();
  status.bypassed_frames = bypassed_frames_.load();
  status.failed_frames = failed_frames_.load();
  status.late_frames = late_frames_.load();
  status.overloaded = overloaded_.load();
  const int64_t runs = model_runs_.exchange(0);
  const int64_t total_us = model_total_us_.exchange(0);
  status.model_average_us = runs > 0 ? total_us / runs : 0;
  status.model_max_us = model_max_us_.exchange(0);
  status.model = model_.load();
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
  if (denoiser == nullptr || broken_.load(std::memory_order_relaxed) ||
      num_frames != frame_size) {
    // Not 10 ms at 48 kHz, or the model failed earlier: leave the audio as
    // WebRTC produced it.
    running_ = false;
    bypassed_frames_.fetch_add(1, std::memory_order_relaxed);
    return;
  }
  if (overloaded_.load(std::memory_order_relaxed)) {
    running_ = false;
    return;
  }
  if (wanted_model_.load(std::memory_order_relaxed) !=
      model_.load(std::memory_order_acquire)) {
    // The model thread is switching models (after finishing the frame it is
    // on, which may be slow): pass the few frames until then through
    // uncleaned and start a new run once it is done.
    running_ = false;
    return;
  }

  const int64_t frame = next_frame_++;
  if (!running_) {
    // The model thread skips anything older and flushes the model first.
    run_start_.store(frame, std::memory_order_relaxed);
    running_ = true;
    recent_frames_ = 0;
    recent_late_ = 0;
  }
  // Frames from before this run that the model thread skipped never count.
  // (std::max) in parentheses: windows.h defines a max macro.
  const int64_t done = (std::max)(cleaned_.load(std::memory_order_acquire),
                                  run_start_.load(std::memory_order_relaxed) - 1);
  if (frame - done >= kSlots - kCushionFrames - 1) {
    // So far behind that the slot about to be written may still be in use.
    GiveWay();
    return;
  }

  const size_t frame_bytes = sizeof(float) * static_cast<size_t>(frame_size);
  auto slot = [&](int64_t number) {
    return slots_.data() +
           static_cast<size_t>(number % kSlots) * static_cast<size_t>(frame_size);
  };
  std::memcpy(slot(frame), buffer, frame_bytes);
  submitted_.store(frame, std::memory_order_release);
  wake_.notify_one();

  const int64_t wanted = frame - kCushionFrames;
  if (wanted < run_start_.load(std::memory_order_relaxed)) {
    // The first few frames of a run, before the cushion has filled.
    std::memset(buffer, 0, frame_bytes);
    return;
  }
  if (cleaned_.load(std::memory_order_acquire) >= wanted) {
    std::memcpy(buffer, slot(wanted), frame_bytes);
  } else {
    // The model thread is still on it: a short gap beats a stalled
    // microphone.
    std::memset(buffer, 0, frame_bytes);
    late_frames_.fetch_add(1, std::memory_order_relaxed);
    ++recent_late_;
  }
  if (++recent_frames_ >= kOverloadWindowFrames) {
    if (recent_late_ > kOverloadLateFrames) {
      GiveWay();
    }
    recent_frames_ = 0;
    recent_late_ = 0;
  }
}

void YappaNoiseSuppressor::GiveWay() {
  // The light model takes over once the model thread has switched, or none.
  running_ = false;
  if (wanted_model_.load(std::memory_order_relaxed) == kModelBest) {
    wanted_model_.store(kModelLight, std::memory_order_relaxed);
  } else {
    overloaded_.store(true);
  }
}

void YappaNoiseSuppressor::ModelThread() {
#if defined(_WIN32)
  // Audio work: ask for the same treatment as other time-critical threads.
  SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_HIGHEST);
#endif
  void* denoiser = nullptr;
  while (denoiser == nullptr) {
    // EnsureLoaded starts this thread just before it publishes the model.
    std::this_thread::sleep_for(std::chrono::milliseconds(1));
    denoiser = denoiser_.load(std::memory_order_acquire);
  }
  const int frame_size = frame_size_.load();
  int64_t next = 0;
  for (;;) {
    {
      std::unique_lock<std::mutex> lock(wake_mutex_);
      // The audio thread notifies without the lock, so a wake-up can be
      // missed; the short timeout bounds what that costs.
      wake_.wait_for(lock, std::chrono::milliseconds(2), [&] {
        return submitted_.load(std::memory_order_acquire) >= next;
      });
    }
    SwitchModel(denoiser);
    const int64_t submitted = submitted_.load(std::memory_order_acquire);
    while (next <= submitted) {
      const int64_t start = run_start_.load(std::memory_order_relaxed);
      if (next < start) {
        // From before the model was last switched off: nobody wants it.
        next = start;
        continue;
      }
      RunModel(denoiser, frame_size, next);
      cleaned_.store(next, std::memory_order_release);
      ++next;
    }
  }
}

void YappaNoiseSuppressor::SwitchModel(void* denoiser) {
  const int wanted = wanted_model_.load(std::memory_order_relaxed);
  if (wanted == model_.load(std::memory_order_relaxed)) {
    return;
  }
  if (api_.set_model(denoiser, static_cast<uint32_t>(wanted)) != 0) {
    // Cannot happen with a matching library; keep the audio flowing.
    broken_.store(true);
  }
  delay_samples_.store(static_cast<int>(api_.delay_samples(denoiser)));
  // Published last: the audio thread starts a new run when it sees it, and
  // the first frame of that run makes RunModel flush the model.
  model_.store(wanted, std::memory_order_release);
}

void YappaNoiseSuppressor::RunModel(void* denoiser,
                                    int frame_size,
                                    int64_t index) {
  float* samples = slots_.data() + static_cast<size_t>(index % kSlots) *
                                       static_cast<size_t>(frame_size);
  if (broken_.load(std::memory_order_relaxed)) {
    return;
  }
  const int64_t start = run_start_.load(std::memory_order_relaxed);
  const float limit = attenuation_limit_db_.load(std::memory_order_relaxed);
  const bool new_run = model_run_start_ != start;
  if (new_run || limit != applied_attenuation_limit_db_) {
    api_.set_attenuation_limit_db(denoiser, limit);
    applied_attenuation_limit_db_ = limit;
  }
  if (new_run) {
    // The model still holds the last frames from before it was switched off.
    // Push silence through so they are not played into this call.
    std::vector<float> silence(static_cast<size_t>(frame_size), 0.0f);
    const int flush_frames = delay_samples_.load() / frame_size + 2;
    for (int i = 0; i < flush_frames; ++i) {
      api_.process(denoiser, silence.data(),
                   static_cast<uint32_t>(frame_size), kFullScale);
    }
    model_run_start_ = start;
  }

  const auto began = std::chrono::steady_clock::now();
  const int32_t result = api_.process(
      denoiser, samples, static_cast<uint32_t>(frame_size), kFullScale);
  const int64_t took_us =
      std::chrono::duration_cast<std::chrono::microseconds>(
          std::chrono::steady_clock::now() - began)
          .count();
  model_total_us_.fetch_add(took_us, std::memory_order_relaxed);
  model_runs_.fetch_add(1, std::memory_order_relaxed);
  int64_t max_us = model_max_us_.load(std::memory_order_relaxed);
  while (took_us > max_us &&
         !model_max_us_.compare_exchange_weak(max_us, took_us,
                                              std::memory_order_relaxed)) {
  }
  if (result != 0) {
    // Keep the call audible rather than risk a stream of bad frames.
    broken_.store(true);
    failed_frames_.fetch_add(1, std::memory_order_relaxed);
    std::memset(samples, 0, sizeof(float) * static_cast<size_t>(frame_size));
    return;
  }
  processed_frames_.fetch_add(1, std::memory_order_relaxed);
}

}  // namespace flutter_webrtc_plugin
