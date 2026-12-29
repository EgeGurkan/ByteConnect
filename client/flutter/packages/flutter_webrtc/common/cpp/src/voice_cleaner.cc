// Added for Byte Connect.
#include "voice_cleaner.h"

#include <windows.h>

namespace {

struct Library {
  void (*set)(int) = nullptr;
  void (*tune)(int, int) = nullptr;
  int (*level)() = nullptr;
  int (*works)() = nullptr;
  void (*process)(float*, int, int) = nullptr;

  Library() {
    HMODULE m = ::LoadLibraryExW(L"bytenoise.dll", nullptr,
                                 LOAD_LIBRARY_SEARCH_APPLICATION_DIR);
    if (!m) return;
    set = reinterpret_cast<void (*)(int)>(::GetProcAddress(m, "byte_noise_set"));
    tune = reinterpret_cast<void (*)(int, int)>(
        ::GetProcAddress(m, "byte_noise_tune"));
    level = reinterpret_cast<int (*)()>(::GetProcAddress(m, "byte_noise_level"));
    works = reinterpret_cast<int (*)()>(::GetProcAddress(m, "byte_noise_works"));
    process = reinterpret_cast<void (*)(float*, int, int)>(
        ::GetProcAddress(m, "byte_noise_process"));
  }
};

Library& Lib() {
  static Library library;
  return library;
}

}  // namespace

VoiceCleaner* VoiceCleaner::Get() {
  // Lives as long as the program: the sound does not ask before it comes.
  static VoiceCleaner* one = new VoiceCleaner();
  Lib();
  return one;
}

void VoiceCleaner::Use(int mode, int limit, int gain) {
  if (Lib().set) Lib().set(mode);
  if (Lib().tune) Lib().tune(limit, gain);
}

int VoiceCleaner::Level() {
  return Lib().level ? Lib().level() : -100;
}

int VoiceCleaner::Now() {
  return Lib().works ? Lib().works() : 0;
}

void VoiceCleaner::Process(int num_bands, int num_frames, int buffer_size,
                           float* buffer) {
  // Ten milliseconds, always.
  if (Lib().process) Lib().process(buffer, num_frames, num_frames * 100);
}
