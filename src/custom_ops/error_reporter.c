// Error reporter trampoline for TfLiteInterpreterOptionsSetErrorReporter.
//
// The TensorFlow Lite C API calls an error reporter with a printf-style format
// string and a va_list, synchronously, on whatever thread hit the error. Dart
// cannot read a va_list, and a Dart NativeCallable.listener runs later on its
// own isolate, after the va_list is gone. So this trampoline formats the
// message here, on the reporting thread, and hands the finished string to the
// listener. flutter_litert passes TfLiteFlutter_ReportError as the reporter and
// the listener's function pointer as user_data. The listener owns the message
// and frees it with TfLiteFlutter_FreeErrorMessage.

#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef FLUTTER_LITERT_ERROR_REPORTER_EXPORT
#if defined(_WIN32)
#define FLUTTER_LITERT_ERROR_REPORTER_EXPORT __declspec(dllexport)
#else
#define FLUTTER_LITERT_ERROR_REPORTER_EXPORT \
  __attribute__((used, visibility("default")))
#endif
#endif

typedef void (*TfLiteFlutterErrorSink)(char* message);

FLUTTER_LITERT_ERROR_REPORTER_EXPORT void TfLiteFlutter_ReportError(
    void* user_data, const char* format, va_list args) {
  if (user_data == NULL || format == NULL) return;

  va_list measure;
  va_copy(measure, args);
  int length = vsnprintf(NULL, 0, format, measure);
  va_end(measure);

  char* message;
  if (length < 0) {
    // The format could not be expanded; report it unformatted.
    size_t format_length = strlen(format);
    message = (char*)malloc(format_length + 1);
    if (message == NULL) return;
    memcpy(message, format, format_length + 1);
  } else {
    message = (char*)malloc((size_t)length + 1);
    if (message == NULL) return;
    vsnprintf(message, (size_t)length + 1, format, args);
  }

  TfLiteFlutterErrorSink sink;
  memcpy(&sink, &user_data, sizeof(sink));
  sink(message);
}

FLUTTER_LITERT_ERROR_REPORTER_EXPORT void TfLiteFlutter_FreeErrorMessage(
    char* message) {
  free(message);
}
