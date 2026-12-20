// ReXGlue-IOS runtime probe: loads ReXGlue runtime libraries, MoltenVK (with Option A
// extension/memory checks for patches 0036-0038), device RAM/4.5 GiB probe, and Patch 0039
// lock-free PPC reservation benchmark. No game code or data.
#include "SelfTest.h"

#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/sysctl.h>
#include <time.h>

#ifdef __APPLE__
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#include <os/proc.h>
#endif
#endif

static char g_frameworks[1024];
static char g_documents[1024];
static char g_last_base_str[32] = "n/a";

void selftest_set_frameworks_dir(const char *path) {
  snprintf(g_frameworks, sizeof g_frameworks, "%s", path ? path : "");
}

void selftest_set_documents_dir(const char *path) {
  snprintf(g_documents, sizeof g_documents, "%s", path ? path : "");
}

const char *selftest_last_guest_base_str(void) {
  return g_last_base_str;
}

void selftest_set_option_a_flags(int direct_upload, int auto_fsi) {
  setenv("REX_IOS_DIRECT_UPLOAD", direct_upload ? "1" : "0", 1);
  setenv("REX_IOS_AUTO_FSI", auto_fsi ? "1" : "0", 1);
}

static void say(selftest_log_fn log, const char *fmt, ...) {
  char buffer[640];
  va_list args;
  va_start(args, fmt);
  vsnprintf(buffer, sizeof buffer, fmt, args);
  va_end(args);
  if (log) log(buffer);
}

__attribute__((weak)) void nfsmw_overlay_set_text(const char *text) { (void)text; }

static int name_order(const void *a, const void *b) {
  return strcmp(*(const char *const *)a, *(const char *const *)b);
}

static uint64_t now_ns(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
}

// ---------------------------------------------------------------------------------------------
// Device RAM & 4.5 GiB ReXGlue guest reservation probe (universal iPad + iPhone w/ iRAM+)
// ---------------------------------------------------------------------------------------------
int selftest_device_ram_info(selftest_log_fn log) {
  uint64_t phys_mem = 0;
  size_t len = sizeof(phys_mem);
  sysctlbyname("hw.memsize", &phys_mem, &len, NULL, 0);
  uint64_t avail_mb = 0;
#if defined(__APPLE__) && TARGET_OS_IPHONE
  avail_mb = (uint64_t)(os_proc_available_memory() / (1024ull * 1024ull));
#endif
  char model[128] = "unknown";
  size_t mlen = sizeof(model);
  sysctlbyname("hw.machine", model, &mlen, NULL, 0);

  say(log, "  Device: %s | Physical RAM: %llu MiB | Available (os_proc): %llu MiB",
      model, (unsigned long long)(phys_mem / (1024ull * 1024ull)),
      (unsigned long long)avail_mb);

  // ReXGlue GuestAddressSpace::MapViewsMac reserves 0x120000000 bytes (4.5 GiB).
  const size_t rex_size = 0x120000000ull;
  void *base = mmap(NULL, rex_size, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (base == MAP_FAILED) {
    snprintf(g_last_base_str, sizeof g_last_base_str, "FAILED");
    say(log, "  FAIL: mmap(4.5 GiB) failed (errno=%d: %s) — enable iRAM+ on iPhone!",
        errno, strerror(errno));
    say(log, "RESULT|FAIL|Device RAM & 4.5 GiB reservation|mmap failed errno=%d", errno);
    return 0;
  }
  uintptr_t addr = (uintptr_t)base;
  snprintf(g_last_base_str, sizeof g_last_base_str, "0x%llx", (unsigned long long)addr);
  munmap(base, rex_size);
  say(log, "  mmap(4.5 GiB) -> %s (OK, released immediately)", g_last_base_str);
  say(log, "RESULT|PASS|Device RAM & 4.5 GiB reservation|%llu MiB free, base %s",
      (unsigned long long)avail_mb, g_last_base_str);
  return 1;
}

// ---------------------------------------------------------------------------------------------
// Runtime libraries check
// ---------------------------------------------------------------------------------------------
int selftest_runtime_libraries(selftest_log_fn log) {
  if (!g_frameworks[0]) {
    say(log, "FAIL: Frameworks folder not set");
    return 0;
  }
  DIR *dir = opendir(g_frameworks);
  if (!dir) {
    say(log, "FAIL: cannot open Frameworks folder");
    return 0;
  }
  char *names[64];
  int count = 0;
  struct dirent *entry;
  while ((entry = readdir(dir)) && count < 64) {
    const size_t n = strlen(entry->d_name);
    if (n > 6 && strcmp(entry->d_name + n - 6, ".dylib") == 0 &&
        strncmp(entry->d_name, "librex", 6) == 0) {
      names[count++] = strdup(entry->d_name);
    }
  }
  closedir(dir);
  qsort(names, (size_t)count, sizeof names[0], name_order);
  if (count == 0) {
    say(log, "FAIL: no ReXGlue libraries in Frameworks");
    return 0;
  }
  say(log, "  %d ReXGlue libraries in Frameworks", count);

  int loaded = 0, modules = 0;
  const char *identity_seen = NULL;
  for (int i = 0; i < count; i++) {
    char path[1200];
    snprintf(path, sizeof path, "%s/%s", g_frameworks, names[i]);
    void *handle = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!handle) {
      const char *error = dlerror();
      say(log, "  FAIL load %s: %.400s", names[i], error ? error : "unknown error");
      continue;
    }
    loaded++;
    typedef const char *(*IdentityFn)(void);
    IdentityFn identity = (IdentityFn)dlsym(handle, "ReXBuildIdentity");
    if (identity) {
      modules++;
      identity_seen = identity();
    }
  }
  say(log, "  Loaded %d of %d libraries; %d runtime modules (build %s)", loaded, count, modules,
      identity_seen ? identity_seen : "n/a");
  for (int i = 0; i < count; i++) free(names[i]);
  const int ok = loaded == count && modules > 0;
  say(log, "%s: ReXGlue runtime libraries load inside the app", ok ? "PASS" : "FAIL");
  return ok;
}

// ---------------------------------------------------------------------------------------------
// MoltenVK probe + Option A (patches 0036-0038) extension & unified-memory verification
// ---------------------------------------------------------------------------------------------
typedef void (*VkVoidFn)(void);
typedef VkVoidFn (*GetInstanceProcAddrFn)(void *instance, const char *name);
typedef struct {
  int32_t sType;
  const void *pNext;
  const char *pApplicationName;
  uint32_t applicationVersion;
  const char *pEngineName;
  uint32_t engineVersion;
  uint32_t apiVersion;
} VkAppInfo;
typedef struct {
  int32_t sType;
  const void *pNext;
  uint32_t flags;
  const VkAppInfo *pApplicationInfo;
  uint32_t enabledLayerCount;
  const char *const *ppEnabledLayerNames;
  uint32_t enabledExtensionCount;
  const char *const *ppEnabledExtensionNames;
} VkInstanceInfo;
typedef struct {
  char extensionName[256];
  uint32_t specVersion;
} VkExtProp;
typedef struct {
  uint32_t propertyFlags;
  uint32_t heapIndex;
} VkMemType;
typedef struct {
  uint64_t size;
  uint32_t flags;
  uint32_t pad;
} VkMemHeap;
typedef struct {
  uint32_t memoryTypeCount;
  VkMemType memoryTypes[32];
  uint32_t memoryHeapCount;
  VkMemHeap memoryHeaps[16];
} VkPhysMemProps;

typedef int32_t (*CreateInstanceFn)(const VkInstanceInfo *, const void *, void **);
typedef void (*DestroyInstanceFn)(void *, const void *);
typedef int32_t (*EnumeratePhysicalDevicesFn)(void *, uint32_t *, void **);
typedef void (*GetPhysicalDevicePropertiesFn)(void *, void *);
typedef void (*GetPhysicalDeviceMemoryPropertiesFn)(void *, VkPhysMemProps *);
typedef int32_t (*EnumerateExtensionsFn)(const char *, uint32_t *, void *);
typedef int32_t (*EnumerateDevExtensionsFn)(void *, const char *, uint32_t *, VkExtProp *);

static void *load_moltenvk(selftest_log_fn log) {
  static const char *candidates[] = {"libMoltenVK.dylib", "MoltenVK.framework/MoltenVK"};
  for (size_t i = 0; i < sizeof candidates / sizeof candidates[0]; i++) {
    char path[1200];
    snprintf(path, sizeof path, "%s/%s", g_frameworks, candidates[i]);
    void *handle = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (handle) {
      say(log, "  Loaded %s", candidates[i]);
      return handle;
    }
    const char *error = dlerror();
    say(log, "  %s: %.300s", candidates[i], error ? error : "not loaded");
  }
  return NULL;
}

static int has_ext(const VkExtProp *exts, uint32_t count, const char *name) {
  for (uint32_t i = 0; i < count; i++) {
    if (strcmp(exts[i].extensionName, name) == 0) return 1;
  }
  return 0;
}

static void log_env(selftest_log_fn log, const char *name) {
  const char *v = getenv(name);
  say(log, "  env %s=%s", name, v ? v : "(unset)");
}

int selftest_moltenvk(selftest_log_fn log) {
  if (!g_frameworks[0]) {
    say(log, "FAIL: Frameworks folder not set");
    return 0;
  }
  log_env(log, "MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS");
  log_env(log, "MVK_CONFIG_PREFILL_METAL_COMMAND_BUFFERS");
  log_env(log, "MVK_CONFIG_SYNCHRONOUS_QUEUE_SUBMITS");
  log_env(log, "MVK_CONFIG_FAST_MATH_ENABLED");
  log_env(log, "REX_IOS_DIRECT_UPLOAD");
  log_env(log, "REX_IOS_AUTO_FSI");

  void *molten = load_moltenvk(log);
  if (!molten) {
    say(log, "FAIL: MoltenVK could not be loaded");
    return 0;
  }
  GetInstanceProcAddrFn gipa = (GetInstanceProcAddrFn)dlsym(molten, "vkGetInstanceProcAddr");
  if (!gipa) {
    say(log, "FAIL: vkGetInstanceProcAddr not exported");
    return 0;
  }
  EnumerateExtensionsFn enumerate_ext =
      (EnumerateExtensionsFn)gipa(NULL, "vkEnumerateInstanceExtensionProperties");
  uint32_t extension_count = 0;
  if (enumerate_ext) enumerate_ext(NULL, &extension_count, NULL);
  say(log, "  Instance extensions available: %u", extension_count);

  CreateInstanceFn create = (CreateInstanceFn)gipa(NULL, "vkCreateInstance");
  if (!create) {
    say(log, "FAIL: vkCreateInstance not found");
    return 0;
  }
  VkAppInfo app = {0, NULL, "ReXGlue-IOS probe", 1, "ReXGlue-IOS", 1, (1u << 22) | (2u << 12)};
  VkInstanceInfo info = {1, NULL, 0, &app, 0, NULL, 0, NULL};
  void *instance = NULL;
  int32_t result = create(&info, NULL, &instance);
  if (result != 0 || !instance) {
    say(log, "FAIL: vkCreateInstance returned %d", result);
    return 0;
  }
  EnumeratePhysicalDevicesFn enumerate =
      (EnumeratePhysicalDevicesFn)gipa(instance, "vkEnumeratePhysicalDevices");
  GetPhysicalDevicePropertiesFn properties =
      (GetPhysicalDevicePropertiesFn)gipa(instance, "vkGetPhysicalDeviceProperties");
  GetPhysicalDeviceMemoryPropertiesFn mem_props_fn =
      (GetPhysicalDeviceMemoryPropertiesFn)gipa(instance, "vkGetPhysicalDeviceMemoryProperties");
  EnumerateDevExtensionsFn dev_exts_fn =
      (EnumerateDevExtensionsFn)gipa(instance, "vkEnumerateDeviceExtensionProperties");
  DestroyInstanceFn destroy = (DestroyInstanceFn)gipa(instance, "vkDestroyInstance");

  uint32_t device_count = 0;
  void *devices[4] = {0};
  if (enumerate) {
    enumerate(instance, &device_count, NULL);
    if (device_count > 4) device_count = 4;
    enumerate(instance, &device_count, devices);
  }
  int ok = device_count > 0 && properties != NULL;
  int fsi_supported = 0;
  int unified_mem_supported = 0;

  for (uint32_t i = 0; ok && i < device_count; i++) {
    _Alignas(8) unsigned char buffer[4096];
    memset(buffer, 0, sizeof buffer);
    properties(devices[i], buffer);
    uint32_t api = 0;
    memcpy(&api, buffer, sizeof api);
    char name[257];
    memcpy(name, buffer + 20, 256);
    name[256] = 0;
    say(log, "  Vulkan device %u: %s, Vulkan %u.%u.%u", i, name, api >> 22, (api >> 12) & 0x3FF,
        api & 0xFFF);

    if (dev_exts_fn) {
      uint32_t dc = 0;
      dev_exts_fn(devices[i], NULL, &dc, NULL);
      if (dc > 0) {
        VkExtProp *exts = (VkExtProp *)calloc(dc, sizeof(VkExtProp));
        if (exts && dev_exts_fn(devices[i], NULL, &dc, exts) == 0) {
          static const char *wanted[] = {
              "VK_EXT_fragment_shader_interlock",
              "VK_KHR_dynamic_rendering",
              "VK_KHR_portability_subset",
              "VK_EXT_robustness2",
              "VK_EXT_descriptor_indexing",
              "VK_KHR_maintenance5",
          };
          say(log, "  Device extensions (%u total):", dc);
          for (size_t k = 0; k < sizeof wanted / sizeof wanted[0]; k++) {
            int yes = has_ext(exts, dc, wanted[k]);
            if (strcmp(wanted[k], "VK_EXT_fragment_shader_interlock") == 0) fsi_supported = yes;
            say(log, "    %s: %s", wanted[k], yes ? "SUPPORTED" : "NOT SUPPORTED");
          }
        }
        free(exts);
      }
    }

    if (mem_props_fn) {
      VkPhysMemProps mp;
      memset(&mp, 0, sizeof mp);
      mem_props_fn(devices[i], &mp);
      say(log, "  Memory types (%u):", mp.memoryTypeCount);
      for (uint32_t m = 0; m < mp.memoryTypeCount && m < 32; m++) {
        uint32_t fl = mp.memoryTypes[m].propertyFlags;
        int is_unified = ((fl & 0x07u) == 0x07u);  // DEVICE_LOCAL | HOST_VISIBLE | HOST_COHERENT
        if (is_unified) unified_mem_supported = 1;
        say(log, "    type[%u] heap=%u flags=0x%x%s%s%s%s", m, mp.memoryTypes[m].heapIndex, fl,
            (fl & 0x01u) ? " DEV_LOCAL" : "",
            (fl & 0x02u) ? " HOST_VIS" : "",
            (fl & 0x04u) ? " HOST_COH" : "",
            is_unified ? "  <-- PATCH 0037 UNIFIED" : "");
      }
    }
  }
  if (destroy) destroy(instance, NULL);
  say(log, "RESULT|%s|Option A MoltenVK Probe|FSI=%s, UnifiedMem=%s",
      ok ? "PASS" : "FAIL",
      fsi_supported ? "YES" : "NO",
      unified_mem_supported ? "YES" : "NO");
  say(log, "%s: Vulkan on Metal through MoltenVK (%u device%s)", ok ? "PASS" : "FAIL", device_count,
      device_count == 1 ? "" : "s");
  return ok;
}

// ---------------------------------------------------------------------------------------------
// Patch 0039 on-device benchmark: 4-thread x 100k-iteration lock-free PPC seqlock reservations
// ---------------------------------------------------------------------------------------------
typedef struct {
  _Alignas(64) _Atomic uint64_t version;
} SeqlockStripe;

static SeqlockStripe g_bench_stripes[4096];
static _Alignas(64) _Atomic uint32_t g_bench_counter = 0;

static inline void cpu_yield(void) {
#if defined(__aarch64__)
  __asm__ volatile("yield" ::: "memory");
#else
  sched_yield();
#endif
}

typedef struct {
  int iters;
} BenchArgs;

static void *seqlock_worker(void *arg) {
  int iters = ((BenchArgs *)arg)->iters;
  SeqlockStripe *s = &g_bench_stripes[(0x4000u >> 7) & 4095u];
  for (int i = 0; i < iters; i++) {
    for (;;) {
      uint64_t v1 = atomic_load_explicit(&s->version, memory_order_acquire);
      if (v1 & 1ull) {
        cpu_yield();
        continue;
      }
      uint32_t cur = atomic_load_explicit(&g_bench_counter, memory_order_relaxed);
      atomic_thread_fence(memory_order_acquire);
      uint64_t v2 = atomic_load_explicit(&s->version, memory_order_relaxed);
      if (v1 != v2) continue;

      uint64_t exp_v = v1;
      if (!atomic_compare_exchange_strong_explicit(&s->version, &exp_v, v1 + 1,
                                                   memory_order_acquire, memory_order_relaxed)) {
        continue;
      }
      uint32_t exp_c = cur;
      int ok = atomic_compare_exchange_strong_explicit(&g_bench_counter, &exp_c, cur + 1,
                                                       memory_order_acq_rel, memory_order_acquire);
      atomic_store_explicit(&s->version, ok ? (v1 + 2) : v1, memory_order_release);
      if (ok) break;
    }
  }
  return NULL;
}

int selftest_ppc_seqlock_bench(selftest_log_fn log) {
  const int kThreads = 4;
  const int kIters = 100000;
  memset(g_bench_stripes, 0, sizeof g_bench_stripes);
  atomic_store(&g_bench_counter, 0);

  pthread_t th[4];
  BenchArgs args = {kIters};
  uint64_t t0 = now_ns();
  for (int i = 0; i < kThreads; i++) pthread_create(&th[i], NULL, seqlock_worker, &args);
  for (int i = 0; i < kThreads; i++) pthread_join(th[i], NULL);
  uint64_t t1 = now_ns();

  uint32_t final_val = atomic_load(&g_bench_counter);
  uint32_t expected = (uint32_t)(kThreads * kIters);
  double ms = (double)(t1 - t0) / 1e6;
  double mops = ((double)expected / ((double)(t1 - t0) / 1e9)) / 1e6;
  int ok = (final_val == expected);
  say(log, "  Patch 0039 seqlock: %u/%u updates in %.1f ms (%.2f M ops/s)",
      final_val, expected, ms, mops);
  say(log, "RESULT|%s|Patch 0039 Lock-Free PPC Reservations|%.2f M ops/s (%u/%u)",
      ok ? "PASS" : "FAIL", mops, final_val, expected);
  return ok;
}

// ---------------------------------------------------------------------------------------------
// Start ReXGlue runtime via librexgluehost.dylib
// ---------------------------------------------------------------------------------------------
static void *load_host(selftest_log_fn log, const char *symbol) {
  if (!g_frameworks[0] || !g_documents[0]) {
    say(log, "FAIL: Frameworks or Documents folder not set");
    return NULL;
  }
  char path[1200];
  snprintf(path, sizeof path, "%s/librexgluehost.dylib", g_frameworks);
  void *handle = dlopen(path, RTLD_NOW | RTLD_LOCAL);
  if (!handle) {
    const char *error = dlerror();
    say(log, "FAIL: cannot load librexgluehost.dylib: %.400s", error ? error : "unknown error");
    return NULL;
  }
  void *entry = dlsym(handle, symbol);
  if (!entry) say(log, "FAIL: %s not found in librexgluehost.dylib", symbol);
  return entry;
}

int selftest_rexglue_headless(selftest_log_fn log) {
  typedef int (*HostFn)(const char *root, selftest_log_fn log);
  HostFn start = (HostFn)load_host(log, "nfsmw_rexhost_memory");
  if (!start) return 0;
  char root[1200];
  snprintf(root, sizeof root, "%s/rexglue", g_documents);
  const int ok = start(root, log);
  say(log, "%s: ReXGlue runtime and guest memory, no game", ok ? "PASS" : "FAIL");
  return ok;
}

int selftest_rexglue_window(selftest_log_fn log, int seconds) {
  typedef int (*HostFn)(const char *root, selftest_log_fn log, int seconds);
  HostFn start = (HostFn)load_host(log, "nfsmw_rexhost_window");
  if (!start) return 0;
  char root[1200];
  snprintf(root, sizeof root, "%s/rexglue", g_documents);
  const int ok = start(root, log, seconds);
  say(log, "%s: ReXGlue ran with Vulkan graphics, window and controller", ok ? "PASS" : "FAIL");
  return ok;
}

int selftest_rexglue_all(selftest_log_fn log, int seconds) {
  typedef int (*HostFn)(const char *root, selftest_log_fn log, int seconds);
  HostFn start = (HostFn)load_host(log, "nfsmw_rexhost_all");
  if (!start) return 0;
  char root[1200];
  snprintf(root, sizeof root, "%s/rexglue", g_documents);
  return start(root, log, seconds);
}

int selftest_rexglue_has_game(void) { return 0; }

int selftest_rexglue_play(selftest_log_fn log, const char *iso, const char *code_folder) {
  (void)log;
  (void)iso;
  (void)code_folder;
  return 0;
}
