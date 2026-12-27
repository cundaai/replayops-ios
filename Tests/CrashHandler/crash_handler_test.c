// Crashes real child processes and checks what the signal handler wrote.
// Runs on macOS (same Darwin signal and Mach APIs as iOS); iOS itself forbids
// fork(), so this can't be an XCTest. Run: Tests/CrashHandler/run.sh
#include "ReplayOpsCrash.h"

#include <dlfcn.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ucontext.h>
#include <sys/wait.h>
#include <unistd.h>

static int failures = 0;
#define CHECK(cond, ...) do { if (!(cond)) { failures++; printf("  FAIL %s:%d ", __FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } } while (0)

__attribute__((noinline)) void ro_test_null_write(volatile int *p) { *p = 42; }
__attribute__((noinline)) int ro_test_recurse(int n) { volatile char buf[512]; buf[0] = (char)n; return ro_test_recurse(n + 1) + buf[0]; }
static volatile int spin = 1;
__attribute__((noinline)) void ro_test_busy_main(void) { while (spin) __asm__ volatile(""); }

static char report[262144];
static const char *path;

/// Stands in for a managed runtime: a null access in "its" code is skipped, any
/// other one is not its own and ends in abort(), as Mono's does.
static volatile int runtime_owns = 1;
static void runtime_handler(int sig, siginfo_t *info, void *uap) {
  (void)sig; (void)info;
  if (!runtime_owns) abort();
  ucontext_t *uc = (ucontext_t *)uap;
#if defined(__arm64__)
  __darwin_arm_thread_state64_set_pc_fptr(uc->uc_mcontext->__ss, (void *)(__darwin_arm_thread_state64_get_pc(uc->uc_mcontext->__ss) + 4));
#else
  uc->uc_mcontext->__ss.__rip += 6; // movl $42, (%rdi)
#endif
}
static void runtime_install(void) {
  struct sigaction a;
  memset(&a, 0, sizeof a);
  a.sa_sigaction = runtime_handler;
  a.sa_flags = SA_SIGINFO;
  sigaction(SIGSEGV, &a, NULL);
  sigaction(SIGBUS, &a, NULL);
}
static void *null_write_thread(void *arg) { (void)arg; for (int i = 0; i < 200; i++) ro_test_null_write(NULL); return NULL; }

static int crash_child(int mode) {
  unlink(path);
  fflush(stdout);
  pid_t pid = fork();
  if (pid == 0) {
    if (mode >= 4) { runtime_install(); ro_crash_set_runtime_first(mode != 7); }
    ro_crash_install(path);
    ro_crash_set_context("{\"sessionId\":\"s-1\",\"seq\":3}");
    if (mode == 0) ro_test_null_write(NULL);
    if (mode == 1) { ro_crash_set_reason("NSRangeException: index 5 beyond bounds"); abort(); }
    if (mode == 2) ro_test_recurse(0);
    if (mode == 3) __builtin_trap();
    if (mode == 4) { // caught by the runtime, on several threads at once
      pthread_t t[6];
      for (int i = 0; i < 6; i++) pthread_create(&t[i], NULL, null_write_thread, NULL);
      null_write_thread(NULL);
      for (int i = 0; i < 6; i++) pthread_join(t[i], NULL);
    }
    if (mode == 5) { ro_test_null_write(NULL); ro_crash_set_reason("PricingException: later"); abort(); }
    if (mode == 6) { runtime_owns = 0; ro_test_null_write(NULL); }
    if (mode == 7) ro_test_null_write(NULL);
    _exit(0);
  }
  int status = 0;
  waitpid(pid, &status, 0);
  FILE *f = fopen(path, "r");
  report[0] = 0;
  if (f) { size_t n = fread(report, 1, sizeof report - 1, f); report[n] = 0; fclose(f); }
  return WIFSIGNALED(status) ? WTERMSIG(status) : -1;
}

static int first_frame_is(const char *symbol) {
  char *frames = strstr(report, "frames\n");
  if (!frames) return 0;
  unsigned long address = strtoul(frames + 7, NULL, 16);
  Dl_info info;
  return dladdr((void *)address, &info) && info.dli_sname && strcmp(info.dli_sname, symbol) == 0;
}

static void *sample_main(void *arg) {
  (void)arg;
  usleep(200000);
  uintptr_t frames[64];
  int n = ro_backtrace_main_thread(frames, 64);
  int found = 0;
  for (int i = 0; i < n; i++) {
    Dl_info info;
    if (dladdr((void *)frames[i], &info) && info.dli_sname && strcmp(info.dli_sname, "ro_test_busy_main") == 0) found = 1;
  }
  CHECK(found, "hang sample did not contain ro_test_busy_main (%d frames)", n);
  spin = 0;
  return NULL;
}

int main(int argc, char **argv) {
  path = argc > 1 ? argv[1] : "/tmp/replayops-crash-test.txt";
  ro_capture_main_thread();

  int sig = crash_child(0);
  CHECK(sig == 11, "segv: child ended with %d", sig);
  CHECK(strstr(report, "signal 11 SIGSEGV") != NULL, "segv: no signal line");
  CHECK(strstr(report, "context {\"sessionId\":\"s-1\",\"seq\":3}") != NULL, "segv: context missing");
  CHECK(first_frame_is("ro_test_null_write"), "segv: first frame is not the faulting function");
  CHECK(strstr(report, "\nend\n") != NULL, "segv: report not terminated");

  sig = crash_child(1);
  CHECK(sig == 6, "abort: child ended with %d", sig);
  CHECK(strstr(report, "NSRangeException: index 5 beyond bounds") != NULL, "abort: reason missing");

  sig = crash_child(2);
  CHECK(sig == 11 || sig == 10, "overflow: child ended with %d", sig);
  CHECK(strstr(report, "replayops-crash 1") != NULL, "overflow: no report (alternate stack not used?)");
  CHECK(first_frame_is("ro_test_recurse"), "overflow: first frame is not the recursing function");

  sig = crash_child(3);
  CHECK(sig == 5, "trap: child ended with %d", sig);
  CHECK(strstr(report, "signal 5 SIGTRAP") != NULL, "trap: no signal line");

  sig = crash_child(4);
  CHECK(sig == -1, "runtime: child ended with %d after exceptions it caught", sig);
  CHECK(report[0] == 0, "runtime: a caught exception left a report");

  sig = crash_child(5);
  CHECK(sig == 6, "runtime, then abort: child ended with %d", sig);
  CHECK(strstr(report, "signal 6 SIGABRT") != NULL, "runtime, then abort: no signal line");
  CHECK(strstr(report, "PricingException: later") != NULL, "runtime, then abort: the real crash is missing");

  sig = crash_child(6);
  CHECK(sig == 6, "not the runtime's: child ended with %d", sig);
  CHECK(strstr(report, "SIGSEGV") != NULL || strstr(report, "SIGBUS") != NULL, "not the runtime's: the first signal is not named");
  CHECK(first_frame_is("ro_test_null_write"), "not the runtime's: first frame is not the faulting function");

  sig = crash_child(7);
  CHECK(strstr(report, "replayops-crash 1") != NULL, "without the setting another handler still comes after ours");

  pthread_t t;
  pthread_create(&t, NULL, sample_main, NULL);
  ro_test_busy_main();
  pthread_join(t, NULL);

  printf("%s (%d failures)\n", failures ? "FAILED" : "crash handler: all checks passed", failures);
  return failures ? 1 : 0;
}
