#ifndef YAPPA_NOISE_SUPPRESSOR_HXX
#define YAPPA_NOISE_SUPPRESSOR_HXX

#include <atomic>
#include <cstdint>
#include <mutex>

#include "rtc_audio_processing.h"

namespace flutter_webrtc_plugin {

// Yappa's machine-learning microphone noise suppressor.
//
// Installed once as WebRTC's capture post-processor, so it sees the microphone
// after echo cancellation and gain control, as 10 ms float frames. The model
// (DeepFilterNet3) lives in the separate yappa_denoise library, which is
// loaded on first use; when that library is missing or a frame is not 48 kHz
// the audio passes through untouched.
//
// The instance is never destroyed: WebRTC keeps a raw pointer to it.
class YappaNoiseSuppressor
    : public libwebrtc::RTCAudioProcessing::CustomProcessing {
 public:
  struct Status {
    bool available = false;
    bool enabled = false;
    int sample_rate_hz = 0;
    int delay_ms = 0;
    int64_t processed_frames = 0;
    int64_t bypassed_frames = 0;
    int64_t failed_frames = 0;
  };

  static YappaNoiseSuppressor* Instance();

  // Turns the suppressor on or off and caps how far noise is turned down
  // (100 dB and above: no cap). Loads the library and the model on the
  // calling thread the first time it is enabled. Must not be called on the
  // audio thread.
  Status Configure(bool enabled, float attenuation_limit_db);

  Status GetStatus() const;

  // The microphone gate: while closed, the microphone is sent as silence
  // (faded over a few milliseconds). Voice activity detection and push to
  // talk use this instead of muting the track, which has to be signalled to
  // the media server and cuts off the start of every sentence. Open by
  // default.
  void SetGateOpen(bool open);

  // The person's microphone volume: a plain gain on what is sent, applied
  // after the model and before the gate. Loud peaks are rounded off instead
  // of clipped. 1 leaves the audio untouched.
  void SetInputGain(float gain);

  // libwebrtc::RTCAudioProcessing::CustomProcessing, on the audio thread.
  void Initialize(int sample_rate_hz, int num_channels) override;
  void Process(int num_bands,
               int num_frames,
               int buffer_size,
               float* buffer) override;
  void Reset(int new_rate) override;
  void Release() override;

 private:
  YappaNoiseSuppressor() = default;
  ~YappaNoiseSuppressor() override = default;

  bool EnsureLoaded();
  void Denoise(int num_frames, float* buffer);
  void ApplyGain(int num_frames, float* buffer);
  void ApplyGate(int num_frames, float* buffer);

  struct Api {
    void* (*create)() = nullptr;
    uint32_t (*frame_size)(const void*) = nullptr;
    uint32_t (*delay_samples)(const void*) = nullptr;
    void (*set_attenuation_limit_db)(void*, float) = nullptr;
    int32_t (*process)(void*, float*, uint32_t, float) = nullptr;
  };

  // Guards loading; never taken on the audio thread.
  std::mutex load_mutex_;
  bool load_attempted_ = false;
  Api api_;

  // Written once by EnsureLoaded, then only read.
  std::atomic<void*> denoiser_{nullptr};
  std::atomic<int> frame_size_{0};
  std::atomic<int> delay_samples_{0};

  std::atomic<bool> enabled_{false};
  std::atomic<bool> gate_open_{true};
  std::atomic<float> input_gain_{1.0f};
  std::atomic<float> attenuation_limit_db_{100.0f};
  std::atomic<int> sample_rate_hz_{0};
  std::atomic<int64_t> processed_frames_{0};
  std::atomic<int64_t> bypassed_frames_{0};
  std::atomic<int64_t> failed_frames_{0};

  // Audio thread only.
  bool running_ = false;
  bool broken_ = false;
  float applied_attenuation_limit_db_ = 100.0f;
  float gate_gain_ = 1.0f;
  float applied_input_gain_ = 1.0f;
};

}  // namespace flutter_webrtc_plugin

#endif  // YAPPA_NOISE_SUPPRESSOR_HXX
