// Added for Byte Connect.
#include "voice_cleaner.h"

#include <atomic>
#include <mutex>
#include <windows.h>

namespace {

struct Library {
  void (*set)(int) = nullptr;
  void (*tune)(int, int) = nullptr;
  int (*level)() = nullptr;
  int (*works)() = nullptr;
  void (*process)(float*, int, int) = nullptr;
};

Library g_lib;
std::mutex g_load_mutex;
std::atomic<bool> g_lib_attempted{false};
std::atomic<bool> g_lib_ready{false};
std::atomic<bool> g_need_process{false};
std::atomic<bool> g_meter_active{false};

void EnsureLoaded() {
  if (g_lib_attempted.load(std::memory_order_acquire)) return;
  std::lock_guard<std::mutex> lock(g_load_mutex);
  if (g_lib_attempted.load(std::memory_order_relaxed)) return;
  HMODULE m = ::LoadLibraryExW(L"bytenoise.dll", nullptr,
                               LOAD_LIBRARY_SEARCH_APPLICATION_DIR);
  if (m) {
    g_lib.set = reinterpret_cast<void (*)(int)>(
        ::GetProcAddress(m, "byte_noise_set"));
    g_lib.tune = reinterpret_cast<void (*)(int, int)>(
        ::GetProcAddress(m, "byte_noise_tune"));
    g_lib.level = reinterpret_cast<int (*)()>(
        ::GetProcAddress(m, "byte_noise_level"));
    g_lib.works = reinterpret_cast<int (*)()>(
        ::GetProcAddress(m, "byte_noise_works"));
    g_lib.process = reinterpret_cast<void (*)(float*, int, int)>(
        ::GetProcAddress(m, "byte_noise_process"));
    g_lib_ready.store(true, std::memory_order_release);
  }
  g_lib_attempted.store(true, std::memory_order_release);
}

}  // namespace

VoiceCleaner* VoiceCleaner::Get() {
  // Lives as long as the program, without eagerly loading bytenoise.dll until
  // custom noise suppression, gate, gain, or mic level metering is requested.
  static VoiceCleaner* one = new VoiceCleaner();
  return one;
}

void VoiceCleaner::Use(int mode, int limit, int gain) {
  const bool need = (mode >= 2) || (limit > -100) || (gain != 100);
  if (!need) {
    g_meter_active.store(false, std::memory_order_relaxed);
    g_need_process.store(false, std::memory_order_release);
    if (g_lib_ready.load(std::memory_order_acquire)) {
      if (g_lib.set) g_lib.set(0);
      if (g_lib.tune) g_lib.tune(-100, 100);
    }
    return;
  }
  EnsureLoaded();
  if (g_lib_ready.load(std::memory_order_acquire)) {
    if (g_lib.set) g_lib.set(mode);
    if (g_lib.tune) g_lib.tune(limit, gain);
    g_need_process.store(true, std::memory_order_release);
  }
}

int VoiceCleaner::Level() {
  EnsureLoaded();
  if (!g_lib_ready.load(std::memory_order_acquire)) return -100;
  g_meter_active.store(true, std::memory_order_relaxed);
  g_need_process.store(true, std::memory_order_release);
  return g_lib.level ? g_lib.level() : -100;
}

int VoiceCleaner::Now() {
  if (!g_lib_ready.load(std::memory_order_acquire)) return 0;
  return g_lib.works ? g_lib.works() : 0;
}

void VoiceCleaner::Process(int num_bands, int num_frames, int buffer_size,
                           float* buffer) {
  if (!g_need_process.load(std::memory_order_acquire) &&
      !g_meter_active.load(std::memory_order_relaxed)) {
    return;
  }
  if (!g_lib_ready.load(std::memory_order_acquire)) return;
  // Ten milliseconds, always.
  if (g_lib.process) g_lib.process(buffer, num_frames, num_frames * 100);
}
