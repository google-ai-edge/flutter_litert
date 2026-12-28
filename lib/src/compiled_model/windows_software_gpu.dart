import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// Whether this Windows PC has no graphics adapter except Microsoft's software
/// renderer (WARP, "Microsoft Basic Render Driver"), as on virtual machines
/// and PCs without a graphics driver.
///
/// GPU inference there runs on the CPU anyway, several times slower than the
/// CPU accelerator, and WARP can crash the process when two isolates run
/// models at the same time (an access violation in d3d10warp.dll). False when
/// DXGI cannot answer, and on every other platform.
final bool windowsHasOnlySoftwareGpu = Platform.isWindows && _onlySoftware();

const int _kSoftwareFlag = 2; // DXGI_ADAPTER_FLAG_SOFTWARE
const int _kMicrosoftVendorId = 0x1414;
const int _kBasicRenderDeviceId = 0x8c;

typedef _Release = int Function(Pointer<Void>);
typedef _EnumAdapters1 =
    int Function(Pointer<Void>, int, Pointer<Pointer<Void>>);
typedef _GetDesc1 = int Function(Pointer<Void>, Pointer<Uint8>);

Pointer<NativeFunction<T>> _method<T extends Function>(
  Pointer<Void> object,
  int index,
) => (object.cast<Pointer<Pointer<Void>>>().value + index).value.cast();

void _release(Pointer<Void> object) => _method<Uint32 Function(Pointer<Void>)>(
  object,
  2,
).asFunction<_Release>()(object);

bool _onlySoftware() {
  final arena = Arena();
  Pointer<Void> factory = nullptr;
  try {
    // Resolve dxgi.dll inside the Windows system directory rather than loading
    // it by bare name (dxgi.dll is not a KnownDLL).
    final getSystemDirectory = DynamicLibrary.open('kernel32.dll')
        .lookupFunction<
          Uint32 Function(Pointer<Uint16>, Uint32),
          int Function(Pointer<Uint16>, int)
        >('GetSystemDirectoryW');
    final sysDirLen = getSystemDirectory(nullptr, 0);
    if (sysDirLen == 0) return false;
    final sysDirBuf = arena<Uint16>(sysDirLen);
    final sysDirWritten = getSystemDirectory(sysDirBuf, sysDirLen);
    if (sysDirWritten == 0 || sysDirWritten >= sysDirLen) return false;
    final sysDir = String.fromCharCodes(sysDirBuf.asTypedList(sysDirWritten));
    final dxgiPath = sysDir.endsWith(r'\')
        ? '${sysDir}dxgi.dll'
        : '$sysDir\\dxgi.dll';
    final create = DynamicLibrary.open(dxgiPath)
        .lookupFunction<
          Int32 Function(Pointer<Uint8>, Pointer<Pointer<Void>>),
          int Function(Pointer<Uint8>, Pointer<Pointer<Void>>)
        >('CreateDXGIFactory1');
    // IID_IDXGIFactory1, 770aae78-f26f-4dba-a829-253c83d1b387.
    const iid = [
      0x78, 0xae, 0x0a, 0x77, 0x6f, 0xf2, 0xba, 0x4d, //
      0xa8, 0x29, 0x25, 0x3c, 0x83, 0xd1, 0xb3, 0x87,
    ];
    final iidPtr = arena<Uint8>(iid.length);
    iidPtr.asTypedList(iid.length).setAll(0, iid);
    final out = arena<Pointer<Void>>();
    if (create(iidPtr, out) < 0) return false;
    factory = out.value;
    final enumAdapters1 =
        _method<Int32 Function(Pointer<Void>, Uint32, Pointer<Pointer<Void>>)>(
          factory,
          12,
        ).asFunction<_EnumAdapters1>();
    // DXGI_ADAPTER_DESC1: VendorId at 256, DeviceId at 260, Flags at 304.
    final desc = arena<Uint8>(312);
    var software = 0;
    for (var i = 0; ; i++) {
      if (enumAdapters1(factory, i, out) < 0) return software > 0;
      final adapter = out.value;
      final status = _method<Int32 Function(Pointer<Void>, Pointer<Uint8>)>(
        adapter,
        10,
      ).asFunction<_GetDesc1>()(adapter, desc);
      _release(adapter);
      if (status < 0) return false;
      int field(int offset) => (desc + offset).cast<Uint32>().value;
      final isSoftware =
          field(304) & _kSoftwareFlag != 0 ||
          (field(256) == _kMicrosoftVendorId &&
              field(260) == _kBasicRenderDeviceId);
      if (!isSoftware) return false;
      software++;
    }
  } catch (_) {
    return false;
  } finally {
    if (factory != nullptr) _release(factory);
    arena.releaseAll();
  }
}
