// Added for Byte Connect: takes the noise out of the microphone (noise/ of the project).
#ifndef VOICE_CLEANER_H
#define VOICE_CLEANER_H

#include "rtc_audio_processing.h"

class VoiceCleaner : public libwebrtc::RTCAudioProcessing::CustomProcessing {
 public:
  static VoiceCleaner* Get();
  static void Use(int mode, int limit, int gain);
  static int Level();
  static int Now();

  void Initialize(int sample_rate_hz, int num_channels) override {}
  void Process(int num_bands, int num_frames, int buffer_size,
               float* buffer) override;
  void Reset(int new_rate) override {}
  void Release() override {}
};

#endif
