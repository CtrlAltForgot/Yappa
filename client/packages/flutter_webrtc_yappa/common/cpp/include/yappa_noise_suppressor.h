#ifndef YAPPA_NOISE_SUPPRESSOR_HXX
#define YAPPA_NOISE_SUPPRESSOR_HXX

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <mutex>
#include <thread>
#include <vector>

#include "rtc_audio_processing.h"

namespace flutter_webrtc_plugin {

// Yappa's machine-learning microphone noise suppressor.
//
// Installed once as WebRTC's capture post-processor, so it sees the microphone
// after echo cancellation and gain control, as 10 ms float frames. The models
// live in the separate yappa_denoise library, which is loaded on first use;
// when that library is missing or a frame is not 48 kHz the audio passes
// through untouched. It runs DPDFNet, the clearest, and falls back to
// DeepFilterNet3, which needs about a third of the CPU time, on a machine
// that cannot keep up with DPDFNet.
//
// The model runs on its own thread, not on WebRTC's audio thread. The audio
// thread hands each frame over and takes back the frame cleaned
// kCushionFrames earlier, so a slow frame (a busy or power-saving CPU) is
// absorbed instead of stalling the whole microphone. A frame that is still not
// ready in time is sent as silence and counted as late. If DPDFNet cannot keep
// up, the light model takes over; if that cannot keep up either, the audio
// passes through uncleaned and the status says so.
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
    // Frames the model thread had not finished in time (sent as silence).
    int64_t late_frames = 0;
    // The model could not keep up and was set aside until it is configured
    // again; the microphone passes through uncleaned.
    bool overloaded = false;
    // Time the model took per 10 ms frame since the previous status read, in
    // microseconds. 0 when no frame ran.
    int64_t model_average_us = 0;
    int64_t model_max_us = 0;
    // The model in use: kModelBest or kModelLight.
    int model = 0;
  };

  // yappa_denoise's model numbers.
  static constexpr int kModelBest = 0;
  static constexpr int kModelLight = 1;

  // Frames of headroom between the audio thread and the model thread.
  static constexpr int kCushionFrames = 3;

  static YappaNoiseSuppressor* Instance();

  // Turns the suppressor on or off and caps how far noise is turned down
  // (100 dB and above: no cap). Loads the library and the models on the
  // calling thread the first time it is enabled. Turning it on starts again
  // with the best model. Must not be called on the audio thread.
  Status Configure(bool enabled, float attenuation_limit_db);

  // Reading resets the model timing window.
  Status GetStatus();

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
  void ModelThread();
  // The current model cannot keep up: hand over to the light one, or give up.
  // Audio thread.
  void GiveWay();
  // Applies wanted_model_ if it changed. Model thread, between frames.
  void SwitchModel(void* denoiser);
  void RunModel(void* denoiser, int frame_size, int64_t index);
  void ApplyGain(int num_frames, float* buffer);
  void ApplyGate(int num_frames, float* buffer);

  struct Api {
    void* (*create)() = nullptr;
    uint32_t (*frame_size)(const void*) = nullptr;
    uint32_t (*delay_samples)(const void*) = nullptr;
    void (*set_attenuation_limit_db)(void*, float) = nullptr;
    int32_t (*process)(void*, float*, uint32_t, float) = nullptr;
    int32_t (*set_model)(void*, uint32_t) = nullptr;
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
  std::atomic<int64_t> late_frames_{0};
  std::atomic<bool> overloaded_{false};
  // The model wanted, and the one the model thread has switched to. While
  // they differ the audio passes through uncleaned.
  std::atomic<int> wanted_model_{kModelBest};
  std::atomic<int> model_{kModelBest};
  std::atomic<bool> broken_{false};
  std::atomic<int64_t> model_total_us_{0};
  std::atomic<int64_t> model_runs_{0};
  std::atomic<int64_t> model_max_us_{0};

  // Frames passed between the audio thread and the model thread. Slot i holds
  // frame number i modulo kSlots. The audio thread writes a slot's input and
  // then publishes its number in submitted_; the model thread cleans it in
  // place and publishes the number in cleaned_. The audio thread reads it back
  // kCushionFrames later, long before the slot is reused.
  static constexpr int kSlots = 32;
  std::vector<float> slots_;
  // Frame number where the current run of the model began; the model is
  // flushed with silence before that frame.
  std::atomic<int64_t> run_start_{0};
  std::atomic<int64_t> submitted_{-1};
  std::atomic<int64_t> cleaned_{-1};
  std::mutex wake_mutex_;
  std::condition_variable wake_;
  std::thread model_thread_;

  // Model thread only.
  int64_t model_run_start_ = -1;
  float applied_attenuation_limit_db_ = 100.0f;

  // Audio thread only.
  bool running_ = false;
  int64_t next_frame_ = 0;
  int recent_frames_ = 0;
  int recent_late_ = 0;
  float gate_gain_ = 1.0f;
  float applied_input_gain_ = 1.0f;
};

}  // namespace flutter_webrtc_plugin

#endif  // YAPPA_NOISE_SUPPRESSOR_HXX
