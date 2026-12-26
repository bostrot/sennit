/// Taking the location, and the rest of what a camera wrote about itself, out
/// of a file without touching the picture.
///
/// A photo that is re-encoded loses all of it anyway. This is for the ones
/// that go out in their own bytes because there was nothing to gain: small
/// ones, screenshots, a video that is light already. Total, like everything
/// that reads files from outside: a file it cannot follow comes back as it is.
library;

import 'dart:convert';
import 'dart:typed_data';

/// [bytes] of a picture without its metadata, or [bytes] itself when there is
/// none, or the format is not one this knows.
///
/// What says how to draw the picture stays: the colour profile, and which way
/// up it goes. HEIC, AVIF and TIFF keep their size and lose only the location,
/// overwritten where it stands — nothing else in them can be moved.
Uint8List stripImageMetadata(Uint8List bytes) {
  try {
    if (_at(bytes, 0, const [0xFF, 0xD8, 0xFF])) return _stripJpeg(bytes);
    if (_at(bytes, 0, _png)) return _stripPng(bytes);
    if (_ascii(bytes, 0, 'RIFF') && _ascii(bytes, 8, 'WEBP')) {
      return _stripWebp(bytes);
    }
    if (_ascii(bytes, 4, 'ftyp') || _tiffEndian(bytes, 0) != null) {
      return _blankLocation(bytes);
    }
  } on RangeError {
    // Cut off half way through a field.
  }
  return bytes;
}

/// The EXIF orientation (1 to 8) of a JPEG, 1 when it has none.
int jpegOrientation(Uint8List bytes) {
  var orientation = 1;
  try {
    if (!_at(bytes, 0, const [0xFF, 0xD8])) return 1;
    _walkJpeg(bytes, (marker, start, end) {
      if (marker == 0xE1 && _ascii(bytes, start + 4, 'Exif\x00\x00')) {
        orientation = _orientation(
          Uint8List.sublistView(bytes, start + 10, end),
        );
      }
    });
  } on RangeError {
    // As far as it could be read.
  }
  return orientation;
}

/// Overwrites the metadata of an MP4 or QuickTime file in [bytes], in place
/// and without changing its length: the place it was filmed, the device, its
/// titles. Returns whether there was any.
///
/// Boxes are renamed `free`, which every player skips. Moving anything would
/// mean rewriting every sample offset in the file.
bool blankVideoMetadata(Uint8List bytes) {
  if (!_ascii(bytes, 4, 'ftyp')) return false;
  var found = false;
  void visit(int from, int to, int depth) {
    var offset = from;
    while (offset + 8 <= to) {
      var size = _u32(bytes, offset);
      var header = 8;
      if (size == 1) {
        if (offset + 16 > to) return;
        // Dart's web ints aside, no file comes near the sign bit.
        size = _u32(bytes, offset + 8) * 0x100000000 + _u32(bytes, offset + 12);
        header = 16;
      } else if (size == 0) {
        size = to - offset;
      }
      if (size < header || offset + size > to) return;
      final type = latin1.decode(
        Uint8List.sublistView(bytes, offset + 4, offset + 8),
      );
      if (const {'udta', 'meta', 'uuid'}.contains(type)) {
        bytes.setRange(offset + 4, offset + 8, ascii.encode('free'));
        bytes.fillRange(offset + header, offset + size, 0);
        found = true;
      } else if ((type == 'moov' && depth == 0) ||
          (type == 'trak' && depth == 1)) {
        visit(offset + header, offset + size, depth + 1);
      }
      offset += size;
    }
  }

  visit(0, bytes.length, 0);
  return found;
}

// --- JPEG -------------------------------------------------------------------

/// Calls [segment] with every marker segment, `0xFF` to end, up to the end of
/// the picture. Returns the offset after its end marker, where a phone may
/// have appended a second picture or a short film.
int _walkJpeg(
  Uint8List b,
  void Function(int marker, int start, int end) segment,
) {
  var offset = 2;
  while (offset + 1 < b.length) {
    if (b[offset] != 0xFF || b[offset + 1] == 0xFF) {
      offset++;
      continue;
    }
    final marker = b[offset + 1];
    if (marker == 0xD9) return offset + 2;
    // A stuffed zero or a restart inside the scan, or a bare marker.
    if (marker == 0 || marker == 1 || (marker >= 0xD0 && marker <= 0xD8)) {
      offset += 2;
      continue;
    }
    final end = offset + 2 + _u16(b, offset + 2);
    if (end > b.length) return b.length;
    segment(marker, offset, end);
    offset = end;
  }
  return b.length;
}

Uint8List _stripJpeg(Uint8List b) {
  final dropped = <(int, int)>[];
  var orientation = 1;
  // After the JFIF header, which has to stay first.
  var insertAt = 2;
  final end = _walkJpeg(b, (marker, start, stop) {
    if (marker == 0xE0 && start == 2) insertAt = stop;
    final exif = marker == 0xE1 && _ascii(b, start + 4, 'Exif\x00\x00');
    if (exif) {
      orientation = _orientation(Uint8List.sublistView(b, start + 10, stop));
    }
    final keep = switch (marker) {
      // JFIF, and Adobe's note on how the colours are stored.
      0xE0 || 0xEE => true,
      0xE2 => _ascii(b, start + 4, 'ICC_PROFILE'),
      // A comment, or any other application segment.
      0xFE || (>= 0xE1 && <= 0xEF) => false,
      _ => true,
    };
    if (!keep) dropped.add((start, stop));
  });
  if (dropped.isEmpty && end == b.length) return b;

  final out = BytesBuilder(copy: false);
  var from = 0;
  void copy(int to) {
    if (to > from) out.add(Uint8List.sublistView(b, from, to));
    from = to;
  }

  copy(insertAt);
  if (orientation != 1) {
    final tiff = _orientationTiff(orientation);
    out.add([0xFF, 0xE1, 0, tiff.length + 8, ...ascii.encode('Exif'), 0, 0]);
    out.add(tiff);
  }
  for (final (start, stop) in dropped) {
    copy(start);
    from = stop;
  }
  copy(end);
  return out.takeBytes();
}

// --- PNG --------------------------------------------------------------------

const _png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];

Uint8List _stripPng(Uint8List b) {
  final out = BytesBuilder(copy: false)..add(Uint8List.sublistView(b, 0, 8));
  var offset = 8;
  var changed = false;
  while (offset + 12 <= b.length) {
    final end = offset + 12 + _u32(b, offset);
    if (end > b.length) return b;
    final type = latin1.decode(
      Uint8List.sublistView(b, offset + 4, offset + 8),
    );
    if (type == 'eXIf') {
      changed = true;
      final orientation = _orientation(
        Uint8List.sublistView(b, offset + 8, end - 4),
      );
      if (orientation != 1) {
        out.add(_pngChunk('eXIf', _orientationTiff(orientation)));
      }
    } else if (const {'tEXt', 'zTXt', 'iTXt', 'tIME'}.contains(type)) {
      changed = true;
    } else {
      out.add(Uint8List.sublistView(b, offset, end));
    }
    offset = end;
    if (type == 'IEND') {
      return changed || end < b.length ? out.takeBytes() : b;
    }
  }
  // No end: not a whole PNG, and not this function's to repair.
  return b;
}

Uint8List _pngChunk(String type, Uint8List data) {
  final body = Uint8List.fromList([...ascii.encode(type), ...data]);
  final out = ByteData(body.length + 8)..setUint32(0, data.length);
  final bytes = out.buffer.asUint8List()..setRange(4, 4 + body.length, body);
  out.setUint32(4 + body.length, _crc32(body));
  return bytes;
}

int _crc32(Uint8List bytes) {
  var crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1;
    }
  }
  return crc ^ 0xFFFFFFFF;
}

// --- WebP -------------------------------------------------------------------

Uint8List _stripWebp(Uint8List b) {
  final body = BytesBuilder();
  var offset = 12;
  var changed = false;
  while (offset + 8 <= b.length) {
    final size = _u32le(b, offset + 4);
    final end = offset + 8 + size + (size & 1);
    if (offset + 8 + size > b.length) return b;
    if (_ascii(b, offset, 'EXIF') || _ascii(b, offset, 'XMP ')) {
      changed = true;
    } else {
      final chunk = Uint8List.fromList(
        Uint8List.sublistView(b, offset, end > b.length ? b.length : end),
      );
      // The header names what follows: no EXIF, no XMP.
      if (_ascii(chunk, 0, 'VP8X')) chunk[8] &= ~0x0C;
      body.add(chunk);
    }
    offset = end;
  }
  if (!changed) return b;
  final data = body.takeBytes();
  final header = ByteData(12)
    ..setUint32(0, 0x52494646)
    ..setUint32(4, data.length + 4, Endian.little)
    ..setUint32(8, 0x57454250);
  return Uint8List.fromList([...header.buffer.asUint8List(), ...data]);
}

// --- TIFF and the containers it sits in -------------------------------------

/// The byte order of a TIFF block at [offset], or null when none starts there.
Endian? _tiffEndian(Uint8List b, int offset) {
  if (_at(b, offset, const [0x49, 0x49, 0x2A, 0x00])) return Endian.little;
  if (_at(b, offset, const [0x4D, 0x4D, 0x00, 0x2A])) return Endian.big;
  return null;
}

/// The value of tag 0x0112 in [tiff], 1 when there is none.
int _orientation(Uint8List tiff) {
  final endian = _tiffEndian(tiff, 0);
  if (endian == null || tiff.length < 8) return 1;
  final data = ByteData.sublistView(tiff);
  final ifd = data.getUint32(4, endian);
  if (ifd + 2 > tiff.length) return 1;
  final count = data.getUint16(ifd, endian);
  for (var i = 0; i < count; i++) {
    final entry = ifd + 2 + i * 12;
    if (entry + 12 > tiff.length) return 1;
    if (data.getUint16(entry, endian) != 0x0112) continue;
    final value = data.getUint16(entry + 8, endian);
    return value >= 1 && value <= 8 ? value : 1;
  }
  return 1;
}

/// A TIFF block that says nothing but which way up the picture goes.
Uint8List _orientationTiff(int orientation) {
  final data = ByteData(26)
    ..setUint32(0, 0x4D4D002A)
    ..setUint32(4, 8)
    ..setUint16(8, 1)
    ..setUint16(10, 0x0112)
    ..setUint16(12, 3)
    ..setUint32(14, 1)
    ..setUint16(18, orientation);
  return data.buffer.asUint8List();
}

/// Bytes per value of each TIFF field type.
const _tiffSizes = [0, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8];

Uint8List _blankLocation(Uint8List source) {
  Uint8List? copy;
  Uint8List writable() => copy ??= Uint8List.fromList(source);

  void blankGps(int base) {
    final endian = _tiffEndian(source, base);
    if (endian == null || base + 8 > source.length) return;
    final data = ByteData.sublistView(source, base);
    void directory(int ifd, void Function(int entry, int tag) visit) {
      if (ifd <= 0 || ifd + 2 > data.lengthInBytes) return;
      final count = data.getUint16(ifd, endian);
      for (var i = 0; i < count; i++) {
        final entry = ifd + 2 + i * 12;
        if (entry + 12 > data.lengthInBytes) return;
        visit(entry, data.getUint16(entry, endian));
      }
    }

    directory(data.getUint32(4, endian), (entry, tag) {
      if (tag != 0x8825) return;
      final gps = data.getUint32(entry + 8, endian);
      directory(gps, (field, _) {
        final type = data.getUint16(field + 2, endian);
        final size =
            (type < _tiffSizes.length ? _tiffSizes[type] : 1) *
            data.getUint32(field + 4, endian);
        if (size > 4) {
          final at = data.getUint32(field + 8, endian);
          if (at + size <= data.lengthInBytes) {
            writable().fillRange(base + at, base + at + size, 0);
          }
        }
        writable().fillRange(base + field, base + field + 12, 0);
      });
      if (gps > 0 && gps + 2 <= data.lengthInBytes) {
        // An empty directory, rather than a pointer to nowhere.
        writable().fillRange(base + gps, base + gps + 2, 0);
      }
    });
  }

  blankGps(0);
  for (var i = 0; i + 10 < source.length; i++) {
    final byte = source[i];
    if (byte == 0x45 && _ascii(source, i, 'Exif\x00\x00')) blankGps(i + 6);
    // The same again as text: `exif:GPSLatitude="48,12.5N"`, or an element.
    if (byte == 0x65 && _ascii(source, i, 'exif:GPS')) {
      for (var j = i + 8; j < i + 80 && j < source.length; j++) {
        if (source[j] == 0x3C) break;
        if (source[j] >= 0x30 && source[j] <= 0x39) writable()[j] = 0x30;
      }
    }
  }
  return copy ?? source;
}

// --- Bytes ------------------------------------------------------------------

int _u16(Uint8List b, int i) => (b[i] << 8) | b[i + 1];

int _u32(Uint8List b, int i) =>
    b[i] * 0x1000000 + (b[i + 1] << 16) + (b[i + 2] << 8) + b[i + 3];

int _u32le(Uint8List b, int i) =>
    b[i + 3] * 0x1000000 + (b[i + 2] << 16) + (b[i + 1] << 8) + b[i];

bool _at(Uint8List b, int offset, List<int> expected) {
  if (offset + expected.length > b.length) return false;
  for (var i = 0; i < expected.length; i++) {
    if (b[offset + i] != expected[i]) return false;
  }
  return true;
}

bool _ascii(Uint8List b, int offset, String expected) =>
    _at(b, offset, expected.codeUnits);
