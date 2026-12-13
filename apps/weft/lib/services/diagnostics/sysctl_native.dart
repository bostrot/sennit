import 'dart:ffi';

import 'package:ffi/ffi.dart';

typedef _SysctlNative =
    Int32 Function(
      Pointer<Utf8> name,
      Pointer<Void> oldp,
      Pointer<Size> oldlenp,
      Pointer<Void> newp,
      Size newlen,
    );
typedef _SysctlDart =
    int Function(
      Pointer<Utf8> name,
      Pointer<Void> oldp,
      Pointer<Size> oldlenp,
      Pointer<Void> newp,
      int newlen,
    );

/// A string sysctl, such as `hw.model` on a Mac.
String? sysctlString(String key) {
  final sysctlbyname = DynamicLibrary.process()
      .lookupFunction<_SysctlNative, _SysctlDart>('sysctlbyname');
  return using((arena) {
    final name = key.toNativeUtf8(allocator: arena);
    const capacity = 128;
    final value = arena<Uint8>(capacity);
    final length = arena<Size>()..value = capacity;
    if (sysctlbyname(name, value.cast(), length, nullptr, 0) != 0) return null;
    return value.cast<Utf8>().toDartString();
  });
}
