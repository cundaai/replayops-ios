// Crashes real child processes and checks what the signal handler wrote.
// Runs on macOS (same Darwin signal and Mach APIs as iOS); iOS itself forbids
// fork(), so this can't be an XCTest. Run: Tests/CrashHandler/run.sh
#include "ReplayOpsCrash.h"

#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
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

static int crash_child(int mode) {
  unlink(path);
  fflush(stdout);
  pid_t pid = fork();
  if (pid == 0) {
    ro_crash_install(path);
    ro_crash_set_context("{\"sessionId\":\"s-1\",\"seq\":3}");
    if (mode == 0) ro_test_null_write(NULL);
    if (mode == 1) { ro_crash_set_reason("NSRangeException: index 5 beyond bounds"); abort(); }
    if (mode == 2) ro_test_recurse(0);
    if (mode == 3) __builtin_trap();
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

  pthread_t t;
  pthread_create(&t, NULL, sample_main, NULL);
  ro_test_busy_main();
  pthread_join(t, NULL);

  printf("%s (%d failures)\n", failures ? "FAILED" : "crash handler: all checks passed", failures);
  return failures ? 1 : 0;
}
