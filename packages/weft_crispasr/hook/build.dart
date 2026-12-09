// Builds libweft_crispasr from the pinned CrispASR source in `native/` with
// CMake, for the platform being built, and bundles it with the app.
//
// The library is compiled here rather than downloaded: the pins in
// native/CMakeLists.txt (commits plus SHA-256) are the whole recipe, so every
// build of the same commit produces the same library, and no prebuilt binary
// has to be trusted or hosted. It takes about a minute of CPU per target, and
// the build directory is kept between runs, so only the first build pays.
//
// Without CMake or a C++ compiler (the bare container the widget tests run
// in, for one) nothing is bundled and the app reports on-device Cohere
// transcription as unavailable, instead of failing the build. 32-bit targets
// are skipped the same way: a 340 MB model does not fit their address space
// in any useful way.
import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';

const _assetName = 'weft_crispasr.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    final code = input.config.code;
    final native = input.packageRoot.resolve('native/');
    output.dependencies.addAll([
      for (final name in [
        'CMakeLists.txt',
        'weft_crispasr.cpp',
        'weft_crispasr.h',
        'exports.txt',
        'exports.map',
      ])
        native.resolve(name),
    ]);

    final target = _Target.of(code);
    if (target == null) {
      _warn(
        'not built for ${code.targetOS}/${code.targetArchitecture}: '
        'no 64-bit target',
      );
      return;
    }
    final cmake = _findTool('cmake', _cmakeHints(code));
    if (cmake == null) {
      _warn('not built: CMake was not found on PATH');
      return;
    }

    final buildDir = Directory.fromUri(
      input.outputDirectoryShared.resolve('cmake-${target.key}/'),
    );
    final configureArgs = [
      '-S',
      native.toFilePath(),
      '-B',
      buildDir.path,
      '-DCMAKE_BUILD_TYPE=Release',
      ...target.cmakeArgs(code),
    ];
    final ninja = target.os == OS.windows
        ? null
        : _findTool('ninja', _cmakeHints(code));
    if (ninja != null &&
        !File('${buildDir.path}/CMakeCache.txt').existsSync()) {
      configureArgs.addAll(['-G', 'Ninja', '-DCMAKE_MAKE_PROGRAM=$ninja']);
    }

    await _run(cmake, configureArgs);
    await _run(cmake, [
      '--build',
      buildDir.path,
      '--target',
      'weft_crispasr',
      '--config',
      'Release',
      '--parallel',
      '${Platform.numberOfProcessors}',
    ]);

    final built = _findBuilt(buildDir, target.libraryName);
    final bundled = File.fromUri(
      input.outputDirectory.resolve(target.libraryName),
    );
    await bundled.parent.create(recursive: true);
    await built.copy(bundled.path);
    await _strip(target, code, bundled);

    output.assets.code.add(
      CodeAsset(
        package: input.packageName,
        name: _assetName,
        linkMode: DynamicLoadingBundled(),
        file: bundled.uri,
      ),
    );
  });
}

/// One platform and CPU the library is built for.
class _Target {
  _Target(this.os, this.arch);

  final OS os;
  final Architecture arch;

  static _Target? of(CodeConfig code) {
    final arch = code.targetArchitecture;
    if (arch != Architecture.arm64 && arch != Architecture.x64) return null;
    final os = code.targetOS;
    if (![OS.android, OS.iOS, OS.macOS, OS.linux, OS.windows].contains(os)) {
      return null;
    }
    return _Target(os, arch);
  }

  String get key => '${os.name}-${arch.name}';

  String get libraryName => switch (os) {
    OS.windows => 'weft_crispasr.dll',
    OS.macOS || OS.iOS => 'libweft_crispasr.dylib',
    _ => 'libweft_crispasr.so',
  };

  String get _appleArch => arch == Architecture.arm64 ? 'arm64' : 'x86_64';

  List<String> cmakeArgs(CodeConfig code) {
    switch (os) {
      case OS.android:
        final ndk = _ndkRoot(code);
        return [
          '-DCMAKE_TOOLCHAIN_FILE=$ndk/build/cmake/android.toolchain.cmake',
          '-DANDROID_ABI=${arch == Architecture.arm64 ? 'arm64-v8a' : 'x86_64'}',
          '-DANDROID_PLATFORM=android-${code.android.targetNdkApi}',
          '-DANDROID_STL=c++_static',
        ];
      case OS.iOS:
        final simulator = code.iOS.targetSdk == IOSSdk.iPhoneSimulator;
        return [
          '-DCMAKE_SYSTEM_NAME=iOS',
          '-DCMAKE_OSX_SYSROOT=${simulator ? 'iphonesimulator' : 'iphoneos'}',
          '-DCMAKE_OSX_ARCHITECTURES=$_appleArch',
          '-DCMAKE_OSX_DEPLOYMENT_TARGET=${code.iOS.targetVersion}',
        ];
      case OS.macOS:
        return [
          '-DCMAKE_OSX_ARCHITECTURES=$_appleArch',
          '-DCMAKE_OSX_DEPLOYMENT_TARGET=${code.macOS.targetVersion}',
        ];
      case OS.windows:
        return ['-A', arch == Architecture.arm64 ? 'ARM64' : 'x64'];
      default:
        final cc = code.cCompiler?.compiler.toFilePath();
        if (cc == null) return const [];
        final cxx = cc.endsWith('clang')
            ? '$cc++'
            : cc.replaceFirst(RegExp(r'gcc$'), 'g++');
        return ['-DCMAKE_C_COMPILER=$cc', '-DCMAKE_CXX_COMPILER=$cxx'];
    }
  }
}

/// The NDK the Flutter tool chose, from its clang:
/// `<ndk>/toolchains/llvm/prebuilt/<host>/bin/clang`.
String _ndkRoot(CodeConfig code) {
  final compiler = code.cCompiler?.compiler;
  if (compiler == null) {
    throw StateError('weft_crispasr: no Android NDK compiler in the config');
  }
  return Directory.fromUri(compiler.resolve('../../../../../')).path;
}

/// Where CMake and Ninja live besides PATH: Homebrew on a Mac, and the
/// CMake the Android SDK manager installs.
List<String> _cmakeHints(CodeConfig code) {
  final hints = <String>['/opt/homebrew/bin', '/usr/local/bin'];
  final sdk = Platform.environment['ANDROID_HOME'];
  if (sdk != null) {
    final dir = Directory('$sdk/cmake');
    if (dir.existsSync()) {
      final versions = dir.listSync().whereType<Directory>().toList()
        ..sort((a, b) => b.path.compareTo(a.path));
      hints.addAll(versions.map((d) => '${d.path}/bin'));
    }
  }
  return hints;
}

String? _findTool(String name, List<String> hints) {
  final exe = Platform.isWindows ? '$name.exe' : name;
  final separator = Platform.isWindows ? ';' : ':';
  final path = Platform.environment['PATH'] ?? '';
  for (final dir in [...path.split(separator), ...hints]) {
    if (dir.isEmpty) continue;
    final file = File('$dir${Platform.pathSeparator}$exe');
    if (file.existsSync()) return file.path;
  }
  return null;
}

File _findBuilt(Directory buildDir, String name) {
  for (final candidate in [
    '${buildDir.path}/$name',
    '${buildDir.path}/Release/$name',
    '${buildDir.path}/bin/Release/$name',
  ]) {
    final file = File(candidate);
    if (file.existsSync()) return file;
  }
  throw StateError('weft_crispasr: $name not found in ${buildDir.path}');
}

/// Drops the local symbols, which are most of an unstripped library and
/// nothing a crash report from a release build can use.
Future<void> _strip(_Target target, CodeConfig code, File library) async {
  if (target.os == OS.windows) return;
  if (target.os == OS.macOS || target.os == OS.iOS) {
    await _run('xcrun', ['strip', '-x', library.path]);
    return;
  }
  final strip = target.os == OS.android
      ? _ndkStrip(code)
      : _findTool('strip', const ['/usr/bin']);
  if (strip != null) await _run(strip, ['--strip-unneeded', library.path]);
}

String? _ndkStrip(CodeConfig code) {
  final compiler = code.cCompiler?.compiler;
  if (compiler == null) return null;
  final name = Platform.isWindows ? 'llvm-strip.exe' : 'llvm-strip';
  final file = File.fromUri(compiler.resolve(name));
  return file.existsSync() ? file.path : null;
}

Future<void> _run(String executable, List<String> arguments) async {
  final result = await Process.run(executable, arguments);
  if (result.exitCode != 0) {
    throw ProcessException(
      executable,
      arguments,
      'exit ${result.exitCode}\n${result.stdout}\n${result.stderr}',
      result.exitCode,
    );
  }
}

void _warn(String message) => stderr.writeln('weft_crispasr: $message');
