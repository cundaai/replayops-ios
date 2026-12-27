#ifndef REPLAYOPS_CRASH_H
#define REPLAYOPS_CRASH_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Installs fatal-signal handlers (SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGTRAP,
/// SIGABRT, SIGSYS). On a crash the handler writes one report to `report_path`
/// using only async-signal-safe calls and pre-allocated memory, then hands the
/// signal to whatever handler was installed before it. The report is read and
/// sent on the next launch. Returns 0 on success.
int ro_crash_install(const char *report_path);

/// Restores the handlers that were installed before `ro_crash_install`.
void ro_crash_uninstall(void);

/// Free-form context written into a report (session id, seq, screen). Copied;
/// call it whenever the context changes.
void ro_crash_set_context(const char *context);

/// What is known about the crash before the signal arrives: an uncaught
/// NSException's name, reason and stack. Copied; written into the report.
void ro_crash_set_reason(const char *reason);

/// For apps on a managed runtime that uses SIGSEGV itself (.NET's Mono): its
/// handler, the one installed before ours, is asked first, and a signal it
/// turns into an exception of its own is no crash. Off by default.
void ro_crash_set_runtime_first(int on);

/// Registers every loaded image (and later dlopen'ed ones) so a crash can name
/// the binary each frame belongs to. Called by `ro_crash_install`; exposed for
/// the hang detector, which needs the table without the signal handlers.
void ro_images_track(void);

/// Image holding `address`: its path, load address (mach header) and UUID.
/// Returns 0 when no tracked image contains the address.
int ro_image_for_address(uintptr_t address, const char **path, uintptr_t *header, uint8_t uuid[16]);

/// The __TEXT range of the image holding `address`, as a crash report's
/// "Binary Images" lists it. Returns 0 when no tracked image contains it.
int ro_image_bounds(uintptr_t address, uintptr_t *start, uintptr_t *end);
/// Load address of the image with this UUID in *this* process, so a frame from
/// a crashed launch can be mapped onto the same binary now. Returns 0 if absent.
int ro_image_header_for_uuid(const uint8_t uuid[16], uintptr_t *header);

/// Remembers the calling thread as the main thread, for the hang sampler. Must
/// be called on the main thread; does nothing elsewhere.
void ro_capture_main_thread(void);

/// Walks the main thread's stack while it is suspended. Used to say *where* the
/// app was stuck when the main thread stops answering. Returns the number of
/// frames written to `out` (0 when the main thread could not be sampled).
int ro_backtrace_main_thread(uintptr_t *out, int max);

/// Removes pointer-authentication bits from a return address (arm64e).
uintptr_t ro_strip_pointer(uintptr_t address);

#ifdef __cplusplus
}
#endif

#endif
