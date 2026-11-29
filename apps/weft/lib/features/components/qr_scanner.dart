import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_matrix/weft_matrix.dart';

import '../../app/localisation.dart';

/// Reads a QR code off another device's screen.
///
/// Matrix QR verification is asymmetric: one device shows a code and the other
/// reads it. Whether this device may be the reader is decided once, here, and
/// the session advertises `m.qr_code.scan.v1` from the same answer — a client
/// that claims to scan without a camera behind it leaves both ends showing a
/// code nobody can read.
///
/// The reader must hand back **raw bytes**. The Matrix payload is binary, so a
/// decoder that only exposes a string re-encodes every byte above 0x7F and the
/// signature check fails.
abstract class QrScanner {
  /// Whether this build can actually read a code. The verification screen
  /// offers the scan option only when it can — a button that opens a camera
  /// that never returns is worse than no button.
  bool get available;

  /// The scanned payload's raw bytes, or null if the user backed out.
  Future<Uint8List?> scan(BuildContext context);
}

/// The scanner for builds with no camera to read with: desktops and the web.
class UnavailableQrScanner implements QrScanner {
  const UnavailableQrScanner();

  @override
  bool get available => false;

  @override
  Future<Uint8List?> scan(BuildContext context) async => null;
}

/// Reads the code with the phone's camera.
///
/// Phones only. A laptop's camera faces the user, not a phone held up to it,
/// and asking someone to aim their phone at their webcam is the worse of the
/// two directions — so the desktop shows its code and the phone reads it.
class CameraQrScanner implements QrScanner {
  const CameraQrScanner();

  @override
  bool get available => true;

  @override
  Future<Uint8List?> scan(BuildContext context) =>
      Navigator.of(context).push<Uint8List>(
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => const QrScanPage(),
        ),
      );
}

/// Whether [platform] gets the camera scanner.
bool cameraScanSupported(TargetPlatform platform, {bool isWeb = kIsWeb}) =>
    !isWeb &&
    (platform == TargetPlatform.android || platform == TargetPlatform.iOS);

/// Overridden in tests. [matrixSessionProvider] reads [QrScanner.available]
/// to decide what to advertise, so the two cannot disagree.
final qrScannerProvider = Provider<QrScanner>(
  (ref) => cameraScanSupported(defaultTargetPlatform)
      ? const CameraQrScanner()
      : const UnavailableQrScanner(),
);

/// The camera view that pops with the first Matrix verification code it sees.
///
/// The camera permission is asked for by the scanner as the view opens, so the
/// system prompt arrives with the reason on screen behind it. A refusal is
/// not a dead end: the page says how to allow it, and closing it returns to
/// the choice where emoji comparison still works.
class QrScanPage extends StatefulWidget {
  const QrScanPage({super.key});

  @override
  State<QrScanPage> createState() => _QrScanPageState();
}

class _QrScanPageState extends State<QrScanPage> {
  final MobileScannerController _controller = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],
  );

  /// Set once a code has been accepted, so a second frame of the same code
  /// does not pop the route twice.
  bool _done = false;

  /// Whether the last code seen was some other QR code — a link, a bridge
  /// login — which earns a hint rather than a cancelled verification.
  bool _wrongCode = false;

  @override
  void dispose() {
    unawaited(_controller.dispose());
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_done) return;
    for (final barcode in capture.barcodes) {
      final bytes = matrixVerificationQr(barcodeBytes(barcode));
      if (bytes != null) {
        _done = true;
        Navigator.of(context).pop(bytes);
        return;
      }
    }
    if (!_wrongCode && capture.barcodes.isNotEmpty) {
      setState(() => _wrongCode = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(l10n.verifyScanTitle),
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: _controller,
            onDetect: _onDetect,
            errorBuilder: (context, error) => _ScanError(error: error),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(WeftSpace.lg),
                child: Semantics(
                  liveRegion: true,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: WeftSpace.md,
                      vertical: WeftSpace.sm,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.6),
                      borderRadius: WeftRadius.allMd,
                    ),
                    child: Text(
                      _wrongCode
                          ? l10n.verifyScanWrongCode
                          : l10n.verifyScanHint,
                      textAlign: TextAlign.center,
                      style: context.text.bodyMedium?.copyWith(
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// What the camera could not do, in words, with the way back.
class _ScanError extends StatelessWidget {
  const _ScanError({required this.error});

  final MobileScannerException error;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(WeftSpace.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.no_photography_outlined,
                color: Colors.white,
                size: 40,
              ),
              const SizedBox(height: WeftSpace.md),
              Text(
                error.errorCode == MobileScannerErrorCode.permissionDenied
                    ? l10n.verifyCameraDenied
                    : l10n.verifyCameraUnavailable,
                textAlign: TextAlign.center,
                style: context.text.bodyMedium?.copyWith(color: Colors.white),
              ),
              const SizedBox(height: WeftSpace.lg),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(l10n.commonBack),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The payload bytes of [barcode], however this platform reports them.
///
/// Android hands back the decoded bytes directly. Apple's Vision returns them
/// parsed from the code's bit stream — or, before iOS 17, only through the
/// field the plugin has since deprecated, which is still the right bytes.
@visibleForTesting
Uint8List? barcodeBytes(Barcode barcode) => switch (barcode.rawDecodedBytes) {
  DecodedBarcodeBytes(:final bytes) => bytes,
  DecodedVisionBarcodeBytes(:final bytes?) => bytes,
  // ignore: deprecated_member_use
  _ => barcode.rawBytes,
};
