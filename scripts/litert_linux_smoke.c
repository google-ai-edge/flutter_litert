/* Smoke-test Linux libLiteRt.so (CPU and WebGPU) and in-process coexistence
 * with libtensorflowlite_c-linux.so without any headers or Flutter SDK.
 *
 * Expects test/assets/add.tflite (a float32 tensor graph computing x + x + x).
 *
 * Usage:
 *   litert_linux_smoke cpu <libLiteRt.so> <add.tflite>
 *   litert_linux_smoke gpu <libLiteRt.so> <add.tflite>
 *   litert_linux_smoke coexist-tflite-first <libLiteRt.so> <libtflc.so> <add.tflite>
 *   litert_linux_smoke coexist-litert-first <libLiteRt.so> <libtflc.so> <add.tflite>
 */
#include <dlfcn.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum {
  kLiteRtAnyTypeString = 8,
  kLiteRtEnvOptionTagRuntimeLibraryDir = 22,
  kLiteRtHwAcceleratorCpu = 1,
  kLiteRtHwAcceleratorGpu = 2,
  kLiteRtTensorBufferLockModeRead = 0,
  kLiteRtTensorBufferLockModeWrite = 1,
};

typedef struct {
  int32_t type;
  union {
    uint8_t bool_value;
    int64_t int_value;
    double real_value;
    const char* str_value;
    const void* ptr_value;
  } value;
} LiteRtAny;

typedef struct {
  int32_t tag;
  LiteRtAny value;
} LiteRtEnvOption;

/* LiteRtRankedTensorType is 72 bytes on 64-bit LP64 Linux (4-byte element_type
 * + 68-byte LiteRtLayout). Opaque here; we only pass a pointer to the C API. */
typedef struct {
  uint8_t bytes[72];
} LiteRtRankedTensorType;

typedef int32_t (*lrt_create_env_fn)(int32_t, const LiteRtEnvOption*, void**);
typedef void (*lrt_destroy_env_fn)(void*);
typedef int32_t (*lrt_create_opts_fn)(void**);
typedef void (*lrt_destroy_opts_fn)(void*);
typedef int32_t (*lrt_set_accel_fn)(void*, int32_t);
typedef int32_t (*lrt_create_model_fn)(void*, const char*, void**);
typedef void (*lrt_destroy_model_fn)(void*);
typedef int32_t (*lrt_create_cm_fn)(void*, void*, void*, void**);
typedef void (*lrt_destroy_cm_fn)(void*);
typedef int32_t (*lrt_get_sig_fn)(void*, size_t, void**);
typedef int32_t (*lrt_get_tensor_fn)(void*, size_t, void**);
typedef int32_t (*lrt_get_type_fn)(void*, LiteRtRankedTensorType*);
typedef int32_t (*lrt_get_req_fn)(void*, size_t, size_t, void**);
typedef int32_t (*lrt_get_req_size_fn)(void*, size_t*);
typedef int32_t (*lrt_create_buf_fn)(void*, const LiteRtRankedTensorType*, void*, void**);
typedef void (*lrt_destroy_buf_fn)(void*);
typedef int32_t (*lrt_lock_buf_fn)(void*, void**, int32_t);
typedef int32_t (*lrt_unlock_buf_fn)(void*);
typedef int32_t (*lrt_run_cm_fn)(void*, size_t, size_t, void**, size_t, void**);
typedef int32_t (*lrt_is_fully_accel_fn)(void*, uint8_t*);

typedef const char* (*tfl_version_fn)(void);
typedef void* (*tfl_model_create_fn)(const char*);
typedef void (*tfl_model_delete_fn)(void*);
typedef void* (*tfl_opts_create_fn)(void);
typedef void (*tfl_opts_delete_fn)(void*);
typedef void* (*tfl_interp_create_fn)(const void*, const void*);
typedef void (*tfl_interp_delete_fn)(void*);
typedef int (*tfl_status_fn)(void*);
typedef void* (*tfl_tensor_fn)(void*, int);
typedef size_t (*tfl_size_fn)(const void*);
typedef int (*tfl_copy_from_fn)(void*, const void*, size_t);
typedef int (*tfl_copy_to_fn)(const void*, void*, size_t);

static void* open_or_die(const char* path) {
  void* h = dlopen(path, RTLD_NOW | RTLD_LOCAL);
  if (!h) {
    fprintf(stderr, "dlopen(%s) failed: %s\n", path, dlerror());
    exit(2);
  }
  return h;
}

static void* sym_or_die(void* h, const char* name) {
  void* p = dlsym(h, name);
  if (!p) {
    fprintf(stderr, "missing symbol %s: %s\n", name, dlerror());
    exit(3);
  }
  return p;
}

static void check_status(int32_t st, const char* what) {
  if (st != 0) {
    fprintf(stderr, "%s failed with LiteRtStatus=%d\n", what, st);
    exit(1);
  }
}

static char* parent_dir(const char* path) {
  const char* slash = strrchr(path, '/');
  if (!slash) return strdup(".");
  size_t len = (size_t)(slash - path);
  if (len == 0) return strdup("/");
  char* out = (char*)malloc(len + 1);
  if (!out) exit(2);
  memcpy(out, path, len);
  out[len] = '\0';
  return out;
}

static void run_litert_with_handle(
    void* h, const char* lib_path, const char* model_path, int32_t accel,
    float input_val, const char* label) {
  lrt_create_env_fn create_env = (lrt_create_env_fn)sym_or_die(h, "LiteRtCreateEnvironment");
  lrt_destroy_env_fn destroy_env = (lrt_destroy_env_fn)sym_or_die(h, "LiteRtDestroyEnvironment");
  lrt_create_opts_fn create_opts = (lrt_create_opts_fn)sym_or_die(h, "LiteRtCreateOptions");
  lrt_destroy_opts_fn destroy_opts = (lrt_destroy_opts_fn)sym_or_die(h, "LiteRtDestroyOptions");
  lrt_set_accel_fn set_accel = (lrt_set_accel_fn)sym_or_die(h, "LiteRtSetOptionsHardwareAccelerators");
  lrt_create_model_fn create_model = (lrt_create_model_fn)sym_or_die(h, "LiteRtCreateModelFromFile");
  lrt_destroy_model_fn destroy_model = (lrt_destroy_model_fn)sym_or_die(h, "LiteRtDestroyModel");
  lrt_create_cm_fn create_cm = (lrt_create_cm_fn)sym_or_die(h, "LiteRtCreateCompiledModel");
  lrt_destroy_cm_fn destroy_cm = (lrt_destroy_cm_fn)sym_or_die(h, "LiteRtDestroyCompiledModel");
  lrt_get_sig_fn get_sig = (lrt_get_sig_fn)sym_or_die(h, "LiteRtGetModelSignature");
  lrt_get_tensor_fn get_in_tensor = (lrt_get_tensor_fn)sym_or_die(h, "LiteRtGetSignatureInputTensorByIndex");
  lrt_get_tensor_fn get_out_tensor = (lrt_get_tensor_fn)sym_or_die(h, "LiteRtGetSignatureOutputTensorByIndex");
  lrt_get_type_fn get_type = (lrt_get_type_fn)sym_or_die(h, "LiteRtGetRankedTensorType");
  lrt_get_req_fn get_in_req = (lrt_get_req_fn)sym_or_die(h, "LiteRtGetCompiledModelInputBufferRequirements");
  lrt_get_req_fn get_out_req = (lrt_get_req_fn)sym_or_die(h, "LiteRtGetCompiledModelOutputBufferRequirements");
  lrt_get_req_size_fn get_req_size = (lrt_get_req_size_fn)sym_or_die(h, "LiteRtGetTensorBufferRequirementsBufferSize");
  lrt_create_buf_fn create_buf = (lrt_create_buf_fn)sym_or_die(h, "LiteRtCreateManagedTensorBufferFromRequirements");
  lrt_destroy_buf_fn destroy_buf = (lrt_destroy_buf_fn)sym_or_die(h, "LiteRtDestroyTensorBuffer");
  lrt_lock_buf_fn lock_buf = (lrt_lock_buf_fn)sym_or_die(h, "LiteRtLockTensorBuffer");
  lrt_unlock_buf_fn unlock_buf = (lrt_unlock_buf_fn)sym_or_die(h, "LiteRtUnlockTensorBuffer");
  lrt_run_cm_fn run_cm = (lrt_run_cm_fn)sym_or_die(h, "LiteRtRunCompiledModel");
  lrt_is_fully_accel_fn is_fully_accel = (lrt_is_fully_accel_fn)sym_or_die(h, "LiteRtCompiledModelIsFullyAccelerated");

  char* runtime_dir = parent_dir(lib_path);
  LiteRtEnvOption env_opt;
  memset(&env_opt, 0, sizeof(env_opt));
  env_opt.tag = kLiteRtEnvOptionTagRuntimeLibraryDir;
  env_opt.value.type = kLiteRtAnyTypeString;
  env_opt.value.value.str_value = runtime_dir;

  void* env = NULL;
  check_status(create_env(1, &env_opt, &env), "LiteRtCreateEnvironment");

  void* model = NULL;
  check_status(create_model(env, model_path, &model), "LiteRtCreateModelFromFile");

  void* opts = NULL;
  check_status(create_opts(&opts), "LiteRtCreateOptions");
  check_status(set_accel(opts, accel), "LiteRtSetOptionsHardwareAccelerators");

  void* cm = NULL;
  check_status(create_cm(env, model, opts, &cm), "LiteRtCreateCompiledModel");

  uint8_t fully_accel = 0;
  check_status(is_fully_accel(cm, &fully_accel), "LiteRtCompiledModelIsFullyAccelerated");

  void* sig = NULL;
  void* in_tensor = NULL;
  void* out_tensor = NULL;
  check_status(get_sig(model, 0, &sig), "LiteRtGetModelSignature");
  check_status(get_in_tensor(sig, 0, &in_tensor), "LiteRtGetSignatureInputTensorByIndex");
  check_status(get_out_tensor(sig, 0, &out_tensor), "LiteRtGetSignatureOutputTensorByIndex");

  LiteRtRankedTensorType in_type, out_type;
  memset(&in_type, 0, sizeof(in_type));
  memset(&out_type, 0, sizeof(out_type));
  check_status(get_type(in_tensor, &in_type), "LiteRtGetRankedTensorType(in)");
  check_status(get_type(out_tensor, &out_type), "LiteRtGetRankedTensorType(out)");

  void* in_req = NULL;
  void* out_req = NULL;
  size_t in_bytes = 0, out_bytes = 0;
  check_status(get_in_req(cm, 0, 0, &in_req), "LiteRtGetCompiledModelInputBufferRequirements");
  check_status(get_out_req(cm, 0, 0, &out_req), "LiteRtGetCompiledModelOutputBufferRequirements");
  check_status(get_req_size(in_req, &in_bytes), "LiteRtGetTensorBufferRequirementsBufferSize(in)");
  check_status(get_req_size(out_req, &out_bytes), "LiteRtGetTensorBufferRequirementsBufferSize(out)");

  void* in_buf = NULL;
  void* out_buf = NULL;
  check_status(create_buf(env, &in_type, in_req, &in_buf), "CreateManagedTensorBuffer(in)");
  check_status(create_buf(env, &out_type, out_req, &out_buf), "CreateManagedTensorBuffer(out)");

  void* in_ptr = NULL;
  check_status(lock_buf(in_buf, &in_ptr, kLiteRtTensorBufferLockModeWrite), "Lock(in)");
  size_t count = in_bytes / sizeof(float);
  float* in_f = (float*)in_ptr;
  for (size_t i = 0; i < count; ++i) in_f[i] = input_val;
  check_status(unlock_buf(in_buf), "Unlock(in)");

  void* ins[1] = {in_buf};
  void* outs[1] = {out_buf};
  check_status(run_cm(cm, 0, 1, ins, 1, outs), "LiteRtRunCompiledModel");

  void* out_ptr = NULL;
  check_status(lock_buf(out_buf, &out_ptr, kLiteRtTensorBufferLockModeRead), "Lock(out)");
  const float* out_f = (const float*)out_ptr;
  float expected = input_val * 3.0f;
  size_t out_count = out_bytes / sizeof(float);
  for (size_t i = 0; i < out_count; ++i) {
    if (fabsf(out_f[i] - expected) > 1e-3f) {
      fprintf(stderr, "[%s] mismatch at %zu: got %f, expected %f\n",
              label, i, out_f[i], expected);
      exit(1);
    }
  }
  float sample = out_count > 0 ? out_f[0] : 0.0f;
  check_status(unlock_buf(out_buf), "Unlock(out)");

  printf("[%s] OK (in=%g, out[0]=%g, elements=%zu, fully_accelerated=%u)\n",
         label, input_val, sample, out_count, (unsigned)fully_accel);

  destroy_buf(in_buf);
  destroy_buf(out_buf);
  destroy_cm(cm);
  destroy_model(model);
  destroy_opts(opts);
  destroy_env(env);
  free(runtime_dir);
}

static void run_tflite_with_handle(
    void* h, const char* model_path, float input_val, const char* label) {
  tfl_version_fn version = (tfl_version_fn)sym_or_die(h, "TfLiteVersion");
  tfl_model_create_fn model_create = (tfl_model_create_fn)sym_or_die(h, "TfLiteModelCreateFromFile");
  tfl_model_delete_fn model_delete = (tfl_model_delete_fn)sym_or_die(h, "TfLiteModelDelete");
  tfl_opts_create_fn opts_create = (tfl_opts_create_fn)sym_or_die(h, "TfLiteInterpreterOptionsCreate");
  tfl_opts_delete_fn opts_delete = (tfl_opts_delete_fn)sym_or_die(h, "TfLiteInterpreterOptionsDelete");
  tfl_interp_create_fn interp_create = (tfl_interp_create_fn)sym_or_die(h, "TfLiteInterpreterCreate");
  tfl_interp_delete_fn interp_delete = (tfl_interp_delete_fn)sym_or_die(h, "TfLiteInterpreterDelete");
  tfl_status_fn allocate = (tfl_status_fn)sym_or_die(h, "TfLiteInterpreterAllocateTensors");
  tfl_status_fn invoke = (tfl_status_fn)sym_or_die(h, "TfLiteInterpreterInvoke");
  tfl_tensor_fn in_tensor_fn = (tfl_tensor_fn)sym_or_die(h, "TfLiteInterpreterGetInputTensor");
  tfl_tensor_fn out_tensor_fn = (tfl_tensor_fn)sym_or_die(h, "TfLiteInterpreterGetOutputTensor");
  tfl_size_fn byte_size = (tfl_size_fn)sym_or_die(h, "TfLiteTensorByteSize");
  tfl_copy_from_fn copy_from = (tfl_copy_from_fn)sym_or_die(h, "TfLiteTensorCopyFromBuffer");
  tfl_copy_to_fn copy_to = (tfl_copy_to_fn)sym_or_die(h, "TfLiteTensorCopyToBuffer");

  void* model = model_create(model_path);
  void* opts = opts_create();
  void* interp = interp_create(model, opts);
  if (!model || !opts || !interp) {
    fprintf(stderr, "[%s] failed to create TFLite interpreter\n", label);
    exit(1);
  }
  if (allocate(interp) != 0) {
    fprintf(stderr, "[%s] AllocateTensors failed\n", label);
    exit(1);
  }
  void* in_t = in_tensor_fn(interp, 0);
  void* out_t = out_tensor_fn(interp, 0);
  size_t in_bytes = byte_size(in_t);
  size_t out_bytes = byte_size(out_t);
  size_t count = in_bytes / sizeof(float);
  float* in_buf = (float*)malloc(in_bytes);
  float* out_buf = (float*)malloc(out_bytes);
  if (!in_buf || !out_buf) exit(2);
  for (size_t i = 0; i < count; ++i) in_buf[i] = input_val;

  if (copy_from(in_t, in_buf, in_bytes) != 0 || invoke(interp) != 0 ||
      copy_to(out_t, out_buf, out_bytes) != 0) {
    fprintf(stderr, "[%s] TFLite inference failed\n", label);
    exit(1);
  }
  float expected = input_val * 3.0f;
  size_t out_count = out_bytes / sizeof(float);
  for (size_t i = 0; i < out_count; ++i) {
    if (fabsf(out_buf[i] - expected) > 1e-3f) {
      fprintf(stderr, "[%s] mismatch at %zu: got %f, expected %f\n",
              label, i, out_buf[i], expected);
      exit(1);
    }
  }
  printf("[%s] OK (version=%s, in=%g, out[0]=%g, elements=%zu)\n",
         label, version(), input_val, out_buf[0], out_count);

  free(in_buf);
  free(out_buf);
  interp_delete(interp);
  opts_delete(opts);
  model_delete(model);
}

int main(int argc, char** argv) {
  if (argc < 4) {
    fprintf(stderr,
            "usage:\n"
            "  %s cpu|gpu <libLiteRt.so> <add.tflite>\n"
            "  %s coexist-tflite-first|coexist-litert-first <libLiteRt.so> <libtflc.so> <add.tflite>\n",
            argv[0], argv[0]);
    return 2;
  }

  const char* mode = argv[1];
  if (strcmp(mode, "cpu") == 0) {
    void* lrt = open_or_die(argv[2]);
    run_litert_with_handle(lrt, argv[2], argv[3], kLiteRtHwAcceleratorCpu, 1.5f, "litert-cpu");
    return 0;
  }
  if (strcmp(mode, "gpu") == 0) {
    void* lrt = open_or_die(argv[2]);
    run_litert_with_handle(lrt, argv[2], argv[3], kLiteRtHwAcceleratorGpu, 2.5f, "litert-gpu");
    return 0;
  }
  if (argc < 5) {
    fprintf(stderr, "coexist modes require <libLiteRt.so> <libtflc.so> <add.tflite>\n");
    return 2;
  }
  if (strcmp(mode, "coexist-tflite-first") == 0) {
    void* tfl = open_or_die(argv[3]);
    run_tflite_with_handle(tfl, argv[4], 1.5f, "tflite-before");
    void* lrt = open_or_die(argv[2]);
    run_litert_with_handle(lrt, argv[2], argv[4], kLiteRtHwAcceleratorCpu, 2.5f, "litert-after");
    run_tflite_with_handle(tfl, argv[4], 3.5f, "tflite-recheck");
    return 0;
  }
  if (strcmp(mode, "coexist-litert-first") == 0) {
    void* lrt = open_or_die(argv[2]);
    run_litert_with_handle(lrt, argv[2], argv[4], kLiteRtHwAcceleratorCpu, 1.5f, "litert-before");
    void* tfl = open_or_die(argv[3]);
    run_tflite_with_handle(tfl, argv[4], 2.5f, "tflite-after");
    run_litert_with_handle(lrt, argv[2], argv[4], kLiteRtHwAcceleratorCpu, 3.5f, "litert-recheck");
    return 0;
  }

  fprintf(stderr, "unknown mode: %s\n", mode);
  return 2;
}
