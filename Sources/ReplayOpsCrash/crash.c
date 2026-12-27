// Fatal-signal capture for the ReplayOps iOS SDK.
//
// Design follows the established crash reporters (PLCrashReporter, KSCrash):
// the handler runs in a process that is already broken, so it touches only
// pre-allocated memory and async-signal-safe calls (open/write/close, mach
// reads that fail instead of faulting), writes one small text report, and
// hands the signal on. Turning addresses into symbols happens on the next
// launch, in a healthy process. No code was taken from those projects.

#include "ReplayOpsCrash.h"

#include <dlfcn.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach/mach.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <unistd.h>

#define RO_MAX_IMAGES 4096
#define RO_MAX_FRAMES 128
#define RO_CONTEXT_SIZE 1024
#define RO_REASON_SIZE 16384

// ── image table ──

typedef struct {
  uintptr_t header;
  uintptr_t start;
  uintptr_t end;
  const char *path;
  uint8_t uuid[16];
} ro_image;

static ro_image g_images[RO_MAX_IMAGES];
static _Atomic int g_image_count = 0;
static pthread_mutex_t g_image_lock = PTHREAD_MUTEX_INITIALIZER;
static atomic_flag g_images_tracking = ATOMIC_FLAG_INIT;

static void ro_add_image(const struct mach_header *mh, intptr_t slide) {
  const struct mach_header_64 *h = (const struct mach_header_64 *)mh;
  if (h->magic != MH_MAGIC_64) return;
  ro_image img;
  memset(&img, 0, sizeof img);
  img.header = (uintptr_t)mh;
  uintptr_t cursor = (uintptr_t)(h + 1);
  for (uint32_t i = 0; i < h->ncmds; i++) {
    const struct load_command *lc = (const struct load_command *)cursor;
    if (lc->cmd == LC_SEGMENT_64) {
      const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
      if (strncmp(seg->segname, "__TEXT", 16) == 0) {
        img.start = (uintptr_t)(seg->vmaddr + slide);
        img.end = img.start + (uintptr_t)seg->vmsize;
      }
    } else if (lc->cmd == LC_UUID) {
      memcpy(img.uuid, ((const struct uuid_command *)lc)->uuid, 16);
    }
    cursor += lc->cmdsize;
  }
  if (!img.start) return;
  Dl_info info;
  img.path = (dladdr(mh, &info) && info.dli_fname) ? info.dli_fname : "?";

  pthread_mutex_lock(&g_image_lock);
  int n = atomic_load(&g_image_count);
  if (n < RO_MAX_IMAGES) {
    g_images[n] = img;
    // Published after the entry is complete, so a reader never sees half of it.
    atomic_store(&g_image_count, n + 1);
  }
  pthread_mutex_unlock(&g_image_lock);
}

void ro_images_track(void) {
  if (atomic_flag_test_and_set(&g_images_tracking)) return;
  // Called back once for every image already loaded, then for each new one.
  _dyld_register_func_for_add_image(ro_add_image);
}

static const ro_image *ro_find_image(uintptr_t address) {
  int n = atomic_load(&g_image_count);
  for (int i = 0; i < n; i++) {
    if (address >= g_images[i].start && address < g_images[i].end) return &g_images[i];
  }
  return NULL;
}

int ro_image_for_address(uintptr_t address, const char **path, uintptr_t *header, uint8_t uuid[16]) {
  const ro_image *img = ro_find_image(address);
  if (!img) return 0;
  if (path) *path = img->path;
  if (header) *header = img->header;
  if (uuid) memcpy(uuid, img->uuid, 16);
  return 1;
}

int ro_image_bounds(uintptr_t address, uintptr_t *start, uintptr_t *end) {
  const ro_image *img = ro_find_image(address);
  if (!img) return 0;
  if (start) *start = img->start;
  if (end) *end = img->end;
  return 1;
}

int ro_image_header_for_uuid(const uint8_t uuid[16], uintptr_t *header) {
  int n = atomic_load(&g_image_count);
  for (int i = 0; i < n; i++) {
    if (memcmp(g_images[i].uuid, uuid, 16) == 0) {
      if (header) *header = g_images[i].header;
      return 1;
    }
  }
  return 0;
}

// ── stack walking ──

uintptr_t ro_strip_pointer(uintptr_t address) {
#if defined(__arm64__)
  // XPACLRI strips the authentication code from x30; it is a NOP on cores
  // without pointer authentication, so this is safe on every arm64 device.
  register uintptr_t x30 __asm__("x30") = address;
  __asm__ volatile("hint #7" : "+r"(x30));
  return x30;
#else
  return address;
#endif
}

/// Reads memory without faulting: a corrupt frame pointer must end the walk,
/// not crash the crash handler.
static int ro_read(uintptr_t address, void *dst, size_t len) {
  vm_size_t got = 0;
  kern_return_t kr = vm_read_overwrite(mach_task_self(), (vm_address_t)address, (vm_size_t)len,
                                       (vm_address_t)dst, &got);
  return kr == KERN_SUCCESS && got == len;
}

/// Follows the frame-pointer chain (always present on Apple platforms).
static int ro_walk(uintptr_t pc, uintptr_t fp, uintptr_t *out, int max) {
  int n = 0;
  if (pc && n < max) out[n++] = ro_strip_pointer(pc);
  for (int guard = 0; fp && n < max && guard < 1024; guard++) {
    uintptr_t record[2];
    if ((fp & (sizeof(uintptr_t) - 1)) != 0 || !ro_read(fp, record, sizeof record)) break;
    uintptr_t ret = ro_strip_pointer(record[1]);
    if (!ret) break;
    out[n++] = ret;
    if (record[0] <= fp) break; // the stack grows down: a caller's frame is always higher
    fp = record[0];
  }
  return n;
}

static mach_port_t g_main_thread = MACH_PORT_NULL;

void ro_capture_main_thread(void) {
  if (g_main_thread == MACH_PORT_NULL && pthread_main_np()) g_main_thread = pthread_mach_thread_np(pthread_self());
}

int ro_backtrace_main_thread(uintptr_t *out, int max) {
  if (g_main_thread == MACH_PORT_NULL || g_main_thread == pthread_mach_thread_np(pthread_self())) return 0;
  ro_images_track();

  uintptr_t pc = 0, fp = 0, lr = 0;
  // While the main thread is suspended nothing here may allocate or take a
  // lock it could be holding (malloc, dyld): only mach calls until resume.
  if (thread_suspend(g_main_thread) != KERN_SUCCESS) return 0;
#if defined(__arm64__)
  arm_thread_state64_t st;
  mach_msg_type_number_t count = ARM_THREAD_STATE64_COUNT;
  if (thread_get_state(g_main_thread, ARM_THREAD_STATE64, (thread_state_t)&st, &count) == KERN_SUCCESS) {
    pc = (uintptr_t)arm_thread_state64_get_pc(st);
    fp = (uintptr_t)arm_thread_state64_get_fp(st);
    lr = (uintptr_t)arm_thread_state64_get_lr(st);
  }
#elif defined(__x86_64__)
  x86_thread_state64_t st;
  mach_msg_type_number_t count = x86_THREAD_STATE64_COUNT;
  if (thread_get_state(g_main_thread, x86_THREAD_STATE64, (thread_state_t)&st, &count) == KERN_SUCCESS) {
    pc = (uintptr_t)st.__rip;
    fp = (uintptr_t)st.__rbp;
  }
#endif
  int n = pc ? ro_walk(pc, fp, out, max) : 0;
  thread_resume(g_main_thread);

  // A leaf function (objc_msgSend, a spin on a lock) keeps its caller in lr
  // without a frame record. Add it when it belongs to a different function
  // than pc and is not already the next frame. dladdr is safe again here.
  lr = ro_strip_pointer(lr);
  if (n >= 1 && max >= 2 && lr && (n < 2 || out[1] != lr)) {
    Dl_info a, b;
    if (dladdr((void *)out[0], &a) && dladdr((void *)lr, &b) && a.dli_saddr != b.dli_saddr) {
      // A stack that filled the buffer gives up its outermost frame for it.
      if (n == max) n--;
      memmove(&out[2], &out[1], (size_t)(n - 1) * sizeof(uintptr_t));
      out[1] = lr;
      n++;
    }
  }
  return n;
}

// ── signal handler ──

static const int g_signals[] = {SIGABRT, SIGBUS, SIGFPE, SIGILL, SIGSEGV, SIGTRAP, SIGSYS};
#define RO_SIGNAL_COUNT (int)(sizeof g_signals / sizeof g_signals[0])

static struct sigaction g_previous[RO_SIGNAL_COUNT];
static int g_installed = 0;
static char g_path[1024];
// Two buffers and an index: a context update never leaves the handler reading
// a half-copied string.
static char g_context[2][RO_CONTEXT_SIZE];
static _Atomic int g_context_index = 0;
static char g_reason[RO_REASON_SIZE];
static _Atomic int g_handling = 0;
static uintptr_t g_frames[RO_MAX_FRAMES];
static stack_t g_altstack;

void ro_crash_set_context(const char *context) {
  int next = 1 - atomic_load(&g_context_index);
  strlcpy(g_context[next], context ? context : "", RO_CONTEXT_SIZE);
  atomic_store(&g_context_index, next);
}

void ro_crash_set_reason(const char *reason) {
  strlcpy(g_reason, reason ? reason : "", RO_REASON_SIZE);
}

static void ro_write(int fd, const char *s) {
  size_t len = strlen(s);
  while (len > 0) {
    ssize_t w = write(fd, s, len);
    if (w <= 0) return;
    s += w;
    len -= (size_t)w;
  }
}

static void ro_write_hex(int fd, uintptr_t v) {
  char buf[2 + 16 + 1];
  static const char digits[] = "0123456789abcdef";
  buf[0] = '0';
  buf[1] = 'x';
  for (int i = 0; i < 16; i++) buf[2 + i] = digits[(v >> ((15 - i) * 4)) & 0xF];
  buf[18] = 0;
  ro_write(fd, buf);
}

static void ro_write_dec(int fd, long long v) {
  char buf[24];
  int i = 23;
  buf[i] = 0;
  int negative = v < 0;
  unsigned long long u = negative ? (unsigned long long)(-v) : (unsigned long long)v;
  do {
    buf[--i] = (char)('0' + (u % 10));
    u /= 10;
  } while (u && i > 1);
  if (negative) buf[--i] = '-';
  ro_write(fd, &buf[i]);
}

static const char *ro_signal_name(int sig) {
  switch (sig) {
    case SIGABRT: return "SIGABRT";
    case SIGBUS: return "SIGBUS";
    case SIGFPE: return "SIGFPE";
    case SIGILL: return "SIGILL";
    case SIGSEGV: return "SIGSEGV";
    case SIGTRAP: return "SIGTRAP";
    case SIGSYS: return "SIGSYS";
    default: return "SIGNAL";
  }
}

static void ro_restore_handlers(void) {
  for (int i = 0; i < RO_SIGNAL_COUNT; i++) sigaction(g_signals[i], &g_previous[i], NULL);
}

/// Where a signal struck: all the report says about it.
typedef struct {
  int sig;
  int code;
  uintptr_t fault, pc, fp, sp, lr;
} ro_strike;

static ro_strike ro_strike_of(int sig, siginfo_t *info, void *uap) {
  ro_strike s = {sig, info ? info->si_code : 0, info ? (uintptr_t)info->si_addr : 0, 0, 0, 0, 0};
  ucontext_t *uc = (ucontext_t *)uap;
  if (uc && uc->uc_mcontext) {
#if defined(__arm64__)
    s.pc = (uintptr_t)__darwin_arm_thread_state64_get_pc(uc->uc_mcontext->__ss);
    s.fp = (uintptr_t)__darwin_arm_thread_state64_get_fp(uc->uc_mcontext->__ss);
    s.sp = (uintptr_t)__darwin_arm_thread_state64_get_sp(uc->uc_mcontext->__ss);
    s.lr = (uintptr_t)__darwin_arm_thread_state64_get_lr(uc->uc_mcontext->__ss);
#elif defined(__x86_64__)
    s.pc = (uintptr_t)uc->uc_mcontext->__ss.__rip;
    s.fp = (uintptr_t)uc->uc_mcontext->__ss.__rbp;
    s.sp = (uintptr_t)uc->uc_mcontext->__ss.__rsp;
#endif
  }
  return s;
}

static void ro_write_report(int fd, const ro_strike *s) {
  int n = ro_walk(s->pc, s->fp, g_frames, RO_MAX_FRAMES);
  uintptr_t lr = ro_strip_pointer(s->lr);

  struct timeval tv;
  gettimeofday(&tv, NULL);

  ro_write(fd, "replayops-crash 1\ntime ");
  ro_write_dec(fd, (long long)tv.tv_sec * 1000 + tv.tv_usec / 1000);
  ro_write(fd, "\nsignal ");
  ro_write_dec(fd, s->sig);
  ro_write(fd, " ");
  ro_write(fd, ro_signal_name(s->sig));
  ro_write(fd, "\ncode ");
  ro_write_dec(fd, s->code);
  ro_write(fd, "\nfault ");
  ro_write_hex(fd, s->fault);
  ro_write(fd, "\nlr ");
  ro_write_hex(fd, lr);
  ro_write(fd, "\ncontext ");
  ro_write(fd, g_context[atomic_load(&g_context_index)]);
  ro_write(fd, "\nreason-begin\n");
  ro_write(fd, g_reason);
  ro_write(fd, "\nreason-end\nframes\n");
  for (int i = 0; i < n; i++) {
    ro_write_hex(fd, g_frames[i]);
    ro_write(fd, "\n");
  }
  ro_write(fd, "images\n");
  int count = atomic_load(&g_image_count);
  for (int i = 0; i < count; i++) {
    const ro_image *img = &g_images[i];
    int used = (lr >= img->start && lr < img->end);
    for (int f = 0; f < n && !used; f++) used = g_frames[f] >= img->start && g_frames[f] < img->end;
    if (!used) continue;
    ro_write_hex(fd, img->start);
    ro_write(fd, " ");
    ro_write_hex(fd, img->end);
    ro_write(fd, " ");
    ro_write_hex(fd, img->header);
    ro_write(fd, " ");
    char uuid[33];
    static const char digits[] = "0123456789abcdef";
    for (int b = 0; b < 16; b++) {
      uuid[b * 2] = digits[img->uuid[b] >> 4];
      uuid[b * 2 + 1] = digits[img->uuid[b] & 0xF];
    }
    uuid[32] = 0;
    ro_write(fd, uuid);
    ro_write(fd, " ");
    ro_write(fd, img->path ? img->path : "?");
    ro_write(fd, "\n");
  }
  ro_write(fd, "end\n");
}

// ── a runtime that uses signals itself ──
//
// Mono turns a null access into a NullReferenceException inside its own SIGSEGV
// handler, by moving the thread's registers to the code that throws. Asked
// first, it either does that, and nothing crashed, or it ends the process with
// abort(), and the report still tells where the first signal struck. (The order
// other crash reporters take next to .NET as well; no code was taken from them.)

static _Atomic int g_runtime_first = 0;

/// Strikes a runtime's handler is working on now, one per thread.
#define RO_ASKED 8
static struct {
  _Atomic uintptr_t thread;
  uintptr_t frame;
  ro_strike strike;
} g_asked[RO_ASKED];

void ro_crash_set_runtime_first(int on) { atomic_store(&g_runtime_first, on); }

/// The previous handler for a signal a managed runtime raises on purpose.
static const struct sigaction *ro_runtime_handler(int sig) {
  if (!atomic_load(&g_runtime_first) || (sig != SIGSEGV && sig != SIGBUS && sig != SIGFPE)) return NULL;
  for (int i = 0; i < RO_SIGNAL_COUNT; i++) {
    if (g_signals[i] != sig) continue;
    const struct sigaction *p = &g_previous[i];
    return (p->sa_flags & SA_SIGINFO) && p->sa_sigaction ? p : NULL;
  }
  return NULL;
}

/// 1 when the runtime took the signal as its own and the thread goes on.
static int ro_runtime_took(const struct sigaction *runtime, int sig, siginfo_t *info, void *uap, const ro_strike *before) {
  uintptr_t self = (uintptr_t)pthread_self();
  int slot = -1;
  for (int i = 0; i < RO_ASKED && slot < 0; i++) {
    uintptr_t free_slot = 0;
    if (atomic_compare_exchange_strong(&g_asked[i].thread, &free_slot, self)) slot = i;
  }
  if (slot >= 0) {
    g_asked[slot].frame = (uintptr_t)__builtin_frame_address(0);
    g_asked[slot].strike = *before;
  }
  runtime->sa_sigaction(sig, info, uap);
  if (slot >= 0) atomic_store(&g_asked[slot].thread, 0);
  ro_strike after = ro_strike_of(sig, info, uap);
  return after.pc != before->pc || after.sp != before->sp;
}

/// The strike a runtime was asked about on this thread when it called abort().
static const ro_strike *ro_strike_behind_abort(void) {
  uintptr_t self = (uintptr_t)pthread_self();
  uintptr_t here = (uintptr_t)__builtin_frame_address(0);
  for (int i = 0; i < RO_ASKED; i++) {
    // Nested in that call: further down the same stack.
    if (atomic_load(&g_asked[i].thread) == self && here < g_asked[i].frame && g_asked[i].frame - here < 1024 * 1024) return &g_asked[i].strike;
  }
  return NULL;
}

static void ro_handle(int sig, siginfo_t *info, void *uap) {
  ro_strike strike = ro_strike_of(sig, info, uap);
  const struct sigaction *runtime = ro_runtime_handler(sig);
  if (runtime && ro_runtime_took(runtime, sig, info, uap, &strike)) return;
  if (sig == SIGABRT) {
    const ro_strike *first = ro_strike_behind_abort();
    if (first) strike = *first;
  }
  if (atomic_exchange(&g_handling, 1)) {
    // Another thread is already writing the report; the process ends when it
    // re-raises. Wait instead of returning into a fault that repeats.
    for (;;) sleep(1);
  }
  // Put the previous handlers back first: whatever happens next (including a
  // fault inside this function) goes to them, not back here.
  ro_restore_handlers();
  int fd = open(g_path, O_WRONLY | O_CREAT | O_TRUNC, 0600);
  if (fd >= 0) {
    ro_write_report(fd, &strike);
    close(fd);
  }
  // Hand the signal on to the app's own crash reporter, or the default action.
  raise(sig);
}

int ro_crash_install(const char *report_path) {
  if (g_installed || !report_path) return -1;
  if (strlcpy(g_path, report_path, sizeof g_path) >= sizeof g_path) return -1;
  ro_images_track();
  ro_capture_main_thread();

  // A stack overflow leaves no stack to run the handler on, so it gets its own.
  // sigaltstack is per thread; this covers the thread that installs (normally
  // main, where runaway recursion in UI code happens).
  if (!g_altstack.ss_sp) {
    size_t size = 64 * 1024;
    g_altstack.ss_sp = malloc(size);
    g_altstack.ss_size = size;
    g_altstack.ss_flags = 0;
    if (g_altstack.ss_sp) sigaltstack(&g_altstack, NULL);
  }

  struct sigaction action;
  memset(&action, 0, sizeof action);
  action.sa_sigaction = ro_handle;
  action.sa_flags = SA_SIGINFO | SA_ONSTACK;
  sigemptyset(&action.sa_mask);
  for (int i = 0; i < RO_SIGNAL_COUNT; i++) {
    if (sigaction(g_signals[i], &action, &g_previous[i]) != 0) {
      for (int j = 0; j < i; j++) sigaction(g_signals[j], &g_previous[j], NULL);
      return -1;
    }
  }
  g_installed = 1;
  return 0;
}

void ro_crash_uninstall(void) {
  if (!g_installed) return;
  ro_restore_handlers();
  g_installed = 0;
}
