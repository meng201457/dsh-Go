// 通用包校验：ZIP 结构、严格 UTF-8 JSON、PNG 完整性与 Unicode 别名。
// 瘦身包不带伙伴/桌宠：这段校验原本跟着宠物的 pack.json 长在 lib/pets/ 里，
// 现在只剩主题包（lib/themes/theme_pack_validator.dart）与工坊在用，搬到这里。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:image/image.dart' as image;

import 'pack_unicode_data.g.dart';

const packRulesSha256 = 'e14e27013d7a766293bdf385dcab966dea22afcb4f995b88d15ef07124922e04';
const packJsonCap = 262144;
const packSheetByteCap = 8388608;
const packSheetCountCap = 64;
const packTotalSheetByteCap = 50331648;
const packSheetSideCap = 4096;
const packSheetDecodedCap = 16777216;
const packSheetNameCap = 120;
const packArchiveByteCap = 67108864;
const packArchiveExpandedCap = 67108864;
const packArchiveEntryCap = 256;
const packJsonDepthCap = 64;
const packPngMetadataChunkCap = 1048576;
const packPngMetadataTotalCap = 67108864;

enum PackValidationProfile { local, market }

class PackValidationException implements Exception {
  const PackValidationException(this.code, [this.path]);
  final String code;
  final String? path;

  @override
  String toString() => 'PackValidationException($code${path == null ? '' : ': $path'})';
}

void _require(bool condition, String code, [String? path]) {
  if (!condition) throw PackValidationException(code, path);
}

class _PackArchiveEntry {
  const _PackArchiveEntry(this.header, this.rawName, this.name);
  final ZipFileHeader header;
  final Uint8List rawName;
  final String name;
}

/// A ZIP directory inspected without extracting paths or decompressing entries.
/// Headers are visited individually, before duplicate names can be collapsed.
class PackArchive {
  PackArchive._(this._bytes, this._entries, this._centralStart, this._offsets);
  final Uint8List _bytes;
  final Map<String, _PackArchiveEntry> _entries;
  final int _centralStart;
  final List<int> _offsets;

  Set<String> get fileNames => Set.unmodifiable(_entries.keys);

  /// An exact root name, or that name in one enclosing top folder.
  List<String> manifestPaths(String basename) =>
      _entries.keys.where((n) => n == basename || (n.endsWith('/$basename') && n.split('/').length == 2)).toList();

  static PackArchive read(Uint8List bytes) {
    _require(bytes.length <= packArchiveByteCap, 'archive-size');
    try {
      final directory = ZipDirectory();
      final entries = <String, _PackArchiveEntry>{};
      final members = <_PackArchiveEntry>[];
      final aliases = <String>{};
      final offsets = <int>[];
      final data = ByteData.sublistView(bytes);
      var count = 0, expanded = 0, cursor = -1;
      for (final header in directory.headers(InputMemoryStream(bytes), files: false, verify: true)) {
        // The iterator allocates at most one header before this gate; never a
        // list sized by a possibly forged declared member count.
        _require(
          ++count <= packArchiveEntryCap && directory.totalCentralDirectoryEntries <= packArchiveEntryCap,
          'archive-entries',
        );
        _require(
          directory.numberOfThisDisk == 0 &&
              directory.diskWithTheStartOfTheCentralDirectory == 0 &&
              header.diskNumberStart == 0,
          'archive-multidisk',
        );
        if (cursor < 0) cursor = directory.centralDirectoryOffset;
        _require(cursor >= 0 && cursor + 46 <= bytes.length, 'archive-directory');
        final nameLength = data.getUint16(cursor + 28, Endian.little);
        final extraLength = data.getUint16(cursor + 30, Endian.little);
        final commentLength = data.getUint16(cursor + 32, Endian.little);
        _require(
          cursor + 46 + nameLength + extraLength + commentLength <=
              directory.centralDirectoryOffset + directory.centralDirectorySize,
          'archive-directory',
        );
        final rawName = Uint8List.sublistView(bytes, cursor + 46, cursor + 46 + nameLength);
        // Python zipfile (market CI) uses UTF-8 flag / CP437 and does not apply
        // the optional Unicode Path extra field. Match that exact choice.
        final name = header.generalPurposeBitFlag & 0x800 != 0
            ? '${_hasUtf8Bom(rawName) ? '\uFEFF' : ''}${utf8.decode(rawName)}'
            : _cp437(rawName);
        cursor += 46 + nameLength + extraLength + commentLength;
        final parts = name.replaceFirst(RegExp(r'/+$'), '').split('/');
        _require(
          name.isNotEmpty &&
              !name.startsWith('/') &&
              !name.contains('\\') &&
              !name.contains('\u0000') &&
              parts.every((p) => p.isNotEmpty && p != '.' && p != '..' && !p.contains(':')),
          'archive-path',
          name,
        );
        _require(aliases.add(packNameAlias(name)), 'archive-duplicate', name);
        final isDirectory = name.endsWith('/');
        final kind = (header.externalFileAttributes >> 16) & 0xf000;
        _require(kind == 0 || kind == (isDirectory ? 0x4000 : 0x8000), 'archive-type', name);
        _require(
          header.generalPurposeBitFlag & 1 == 0 && (header.compressionMethod == 0 || header.compressionMethod == 8),
          'archive-encoding',
          name,
        );
        _require(
          header.uncompressedSize >= 0 && header.uncompressedSize <= packArchiveExpandedCap - expanded,
          'archive-expanded-size',
          name,
        );
        expanded += header.uncompressedSize;
        offsets.add(header.localHeaderOffset);
        final entry = _PackArchiveEntry(header, rawName, name);
        members.add(entry);
        if (!isDirectory) entries[name] = entry;
      }
      _require(directory.filePosition >= 0, 'archive-invalid');
      _require(count == directory.totalCentralDirectoryEntries, 'archive-directory');
      _require(count <= packArchiveEntryCap, 'archive-entries');
      offsets.sort();
      final archive = PackArchive._(bytes, entries, directory.centralDirectoryOffset, offsets);
      // Even a dropped extra (or a directory) may claim another member's local
      // header as its payload. Validate every declared interval before returning;
      // actual decompression and CRC checks remain bounded, on-demand reads.
      for (final entry in members) {
        archive._memberStart(entry);
      }
      return archive;
    } on PackValidationException {
      rethrow;
    } on Object {
      throw const PackValidationException('archive-invalid');
    }
  }

  int _memberStart(_PackArchiveEntry entry) {
    final header = entry.header, path = entry.name;
    final offset = header.localHeaderOffset;
    _require(offset >= 0 && offset <= _bytes.length - 30, 'archive-header', path);
    final data = ByteData.sublistView(_bytes);
    _require(data.getUint32(offset, Endian.little) == 0x04034b50, 'archive-header', path);
    final flags = data.getUint16(offset + 6, Endian.little);
    _require(
      flags & 0x61 == 0 &&
          flags == header.generalPurposeBitFlag &&
          data.getUint16(offset + 8, Endian.little) == header.compressionMethod,
      'archive-encoding',
      path,
    );
    final nameLength = data.getUint16(offset + 26, Endian.little);
    final extraLength = data.getUint16(offset + 28, Endian.little);
    final start = offset + 30 + nameLength + extraLength;
    _require(start <= _centralStart && nameLength == entry.rawName.length, 'archive-member-range', path);
    for (var i = 0; i < nameLength; i++) {
      _require(_bytes[offset + 30 + i] == entry.rawName[i], 'archive-local-name', path);
    }
    final next = _offsets.firstWhere((p) => p > offset, orElse: () => _centralStart);
    _require(
      _offsets.where((p) => p == offset).length == 1 &&
          header.compressedSize >= 0 &&
          header.compressedSize <= next - start &&
          start + header.compressedSize <= _centralStart,
      'archive-member-range',
      path,
    );
    return start;
  }

  /// Reads only this member, with a hard output budget applied before each
  /// inflate write. Declared lengths, actual EOF, trailing data and CRC agree.
  Uint8List readFile(String path, {required int maxBytes}) {
    final entry = _entries[path];
    _require(entry != null, 'archive-member-missing', path);
    final header = entry!.header;
    _require(maxBytes >= 0 && header.uncompressedSize <= maxBytes, 'archive-member-size', path);
    try {
      final start = _memberStart(entry);
      final compressed = Uint8List.sublistView(_bytes, start, start + header.compressedSize);
      final Uint8List result;
      if (header.compressionMethod == 0) {
        _require(compressed.length == header.uncompressedSize, 'archive-member-size', path);
        result = compressed;
      } else {
        result = _inflateBounded(compressed, header.uncompressedSize, 'archive', path);
      }
      _require(getCrc32(result) == header.crc32, 'archive-member-crc', path);
      return result;
    } on PackValidationException {
      rethrow;
    } on Object {
      throw PackValidationException('archive-member-invalid', path);
    }
  }
}

// CP437 bytes 128..255. ASCII/control bytes map to their Unicode code points,
// as Python's codec does; these are not the DOS graphical control glyphs.
String _cp437(Uint8List bytes) {
  const high =
      'ÇüéâäàåçêëèïîìÄÅÉæÆôöòûùÿÖÜ¢£¥₧ƒáíóúñÑªº¿⌐¬½¼¡«»░▒▓│┤╡╢╖╕╣║╗╝╜╛┐└┴┬├─┼╞╟╚╔╩╦╠═╬╧╨╤╥╙╘╒╓╫╪┘┌█▄▌▐▀αßΓπΣσµτΦΘΩδ∞φε∩≡±≥≤⌠⌡÷≈°∙·√ⁿ²■ ';
  return String.fromCharCodes([for (final b in bytes) b < 128 ? b : high.codeUnitAt(b - 128)]);
}

Uint8List _inflateBounded(Uint8List bytes, int expected, String kind, String path) {
  final result = _inflateAtMost(bytes, expected, kind, path, reserveFull: true);
  _require(result.length == expected, '$kind-member-size', path);
  return result;
}

Uint8List _inflateAtMost(Uint8List bytes, int cap, String kind, String path, {bool reserveFull = false}) {
  final input = InputMemoryStream(bytes);
  final output = _PackBoundedOutput(cap, '$kind-member-size', path, initialSize: reserveFull ? cap : 0);
  try {
    final inflater = Inflate.stream(input, output: output, throwOnError: true);
    _require(inflater.isFinished, '$kind-deflate-truncated', path);
    _require(input.isEOS, '$kind-deflate-trailing', path);
    return output.getBytes();
  } on PackValidationException {
    rethrow;
  } on Object {
    throw PackValidationException('$kind-deflate-invalid', path);
  }
}

// It must extend OutputMemoryStream: archive's Inflate otherwise substitutes
// an unbounded internal memory buffer before draining into the supplied sink.
class _PackBoundedOutput extends OutputMemoryStream {
  _PackBoundedOutput(this.cap, this.code, this.path, {required int initialSize})
    : _capacity = initialSize,
      super(size: initialSize);
  final int cap;
  final String code, path;
  int _capacity;
  void _room(int count) {
    _require(count >= 0 && count <= cap - length, code, path);
    final wanted = length + count;
    if (wanted > _capacity) {
      var next = _capacity == 0 ? 128 : _capacity * 2;
      if (next < wanted) next = wanted;
      if (next > cap) next = cap;
      // Reserve explicitly so OutputMemoryStream's private geometric growth
      // never allocates past our cap. Empty metadata allocates no payload.
      super.reserve(next);
      _capacity = next;
    }
  }

  @override
  void reserve(int total) {
    _require(total >= 0 && total <= cap, code, path);
    super.reserve(total);
    if (total > _capacity) _capacity = total;
  }

  @override
  void writeByte(int value) {
    _room(1);
    super.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    _room(length ?? bytes.length);
    super.writeBytes(bytes, length: length);
  }

  @override
  void writeStream(InputStream stream) {
    _room(stream.length);
    super.writeStream(stream);
  }

  @override
  void writeBackReference(int distance, int count) {
    _room(count);
    super.writeBackReference(distance, count);
  }
}

/// Strict bounded JSON: checks decoded keys before a Map could overwrite them.
/// The returned values still use Dart's own string and number decoder.
Object? decodePackJson(Uint8List bytes, {int maxBytes = packJsonCap}) {
  _require(bytes.length <= maxBytes, 'pack-size');
  // utf8.decode silently removes this marker; Python's JSON parser rejects it.
  _require(!_hasUtf8Bom(bytes), 'json-bom');
  try {
    return _PackJsonReader(utf8.decode(bytes)).read();
  } on FormatException {
    throw const PackValidationException('json-syntax');
  }
}

bool _hasUtf8Bom(Uint8List bytes) => bytes.length >= 3 && bytes[0] == 0xef && bytes[1] == 0xbb && bytes[2] == 0xbf;

void _checkUnicode(String value) {
  for (var i = 0; i < value.length; i++) {
    final c = value.codeUnitAt(i);
    if (c >= 0xd800 && c <= 0xdbff) {
      _require(
        i + 1 < value.length && value.codeUnitAt(i + 1) >= 0xdc00 && value.codeUnitAt(i + 1) <= 0xdfff,
        'json-unicode',
      );
      i++;
    } else {
      _require(c < 0xdc00 || c > 0xdfff, 'json-unicode');
    }
  }
}

class _PackJsonReader {
  _PackJsonReader(this.text);
  final String text;
  int at = 0;
  static final number = RegExp(r'-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?');

  void whitespace() {
    while (at < text.length &&
        (text.codeUnitAt(at) == 32 ||
            text.codeUnitAt(at) == 9 ||
            text.codeUnitAt(at) == 10 ||
            text.codeUnitAt(at) == 13)) {
      at++;
    }
  }

  bool take(String char) {
    whitespace();
    if (at < text.length && text[at] == char) {
      at++;
      return true;
    }
    return false;
  }

  Object? read() {
    final value = valueAt(0);
    whitespace();
    _require(at == text.length, 'json-syntax');
    return value;
  }

  String string() {
    whitespace();
    _require(at < text.length && text[at] == '"', 'json-syntax');
    final start = at++;
    while (at < text.length) {
      final c = text.codeUnitAt(at++);
      if (c == 34) {
        final result = jsonDecode(text.substring(start, at)) as String;
        _checkUnicode(result);
        return result;
      }
      if (c == 92) at++; // jsonDecode validates this escape, including \u.
    }
    throw const PackValidationException('json-syntax');
  }

  Object? valueAt(int depth) {
    _require(depth <= packJsonDepthCap, 'json-depth');
    whitespace();
    _require(at < text.length, 'json-syntax');
    final c = text[at];
    if (c == '"') return string();
    if (c == '{') {
      at++;
      final map = <String, Object?>{};
      if (take('}')) return map;
      do {
        _require(depth + 1 <= packJsonDepthCap, 'json-depth');
        final key = string();
        _require(!map.containsKey(key), 'json-duplicate-key', key);
        _require(take(':'), 'json-syntax');
        map[key] = valueAt(depth + 1);
      } while (take(','));
      _require(take('}'), 'json-syntax');
      return map;
    }
    if (c == '[') {
      at++;
      final list = <Object?>[];
      if (take(']')) return list;
      do {
        list.add(valueAt(depth + 1));
      } while (take(','));
      _require(take(']'), 'json-syntax');
      return list;
    }
    for (final literal in const {'true': true, 'false': false, 'null': null}.entries) {
      if (text.startsWith(literal.key, at)) {
        at += literal.key.length;
        return literal.value;
      }
    }
    final match = number.matchAsPrefix(text, at);
    _require(match != null, 'json-syntax');
    at = match!.end;
    final result = jsonDecode(match[0]!) as num;
    _require(result.isFinite, 'json-number');
    return result;
  }
}

/// Header probe retained for callers; import validation always checks the
/// complete PNG, including CRCs, bounded IDAT and an actual pixel decode.
(int, int)? pngSize(Uint8List bytes) {
  const signature = [137, 80, 78, 71, 13, 10, 26, 10];
  if (bytes.length < 24) return null;
  for (var i = 0; i < 8; i++) {
    if (bytes[i] != signature[i]) return null;
  }
  if (String.fromCharCodes(bytes.sublist(12, 16)) != 'IHDR') return null;
  final data = ByteData.sublistView(bytes);
  return (data.getUint32(16), data.getUint32(20));
}

/// Whether a sheet passes the same complete, bounded check used on import.
/// Retained for existing callers; there is only one PNG validation path.
bool pngIntact(Uint8List bytes) {
  try {
    _validatePng(bytes, 'sheet');
    return true;
  } on Object {
    return false;
  }
}

(int, int) _validatePng(Uint8List bytes, String path) {
  _require(bytes.length <= packSheetByteCap, 'sheet-size', path);
  final size = pngSize(bytes);
  _require(size != null && bytes.length >= 33, 'png-header', path);
  final (w, h) = size!;
  _require(
    w > 0 && h > 0 && w <= packSheetSideCap && h <= packSheetSideCap && w * h * 4 <= packSheetDecodedCap,
    'sheet-decoded-size',
    path,
  );
  final data = ByteData.sublistView(bytes);
  _require(data.getUint32(8) == 13, 'png-header', path);
  final depth = bytes[24], color = bytes[25], interlace = bytes[28];
  const depths = {
    0: [1, 2, 4, 8, 16],
    2: [8, 16],
    3: [1, 2, 4, 8],
    4: [8, 16],
    6: [8, 16],
  };
  const channels = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4};
  _require(depths[color]?.contains(depth) ?? false, 'png-format', path);
  _require(bytes[26] == 0 && bytes[27] == 0 && interlace <= 1, 'png-format', path);
  final idat = BytesBuilder(copy: false);
  // The shared rules define a pixel decode of rendering chunks only. Every
  // original chunk's CRC and compressed metadata are still checked first;
  // unrelated ancillary handling must not differ between Pillow and Dart.
  final rendering = BytesBuilder(copy: false)..add(Uint8List.sublistView(bytes, 0, 8));
  var at = 8, paletteEntries = 0, metadataBytes = 0;
  var ended = false, sawIdat = false, idatEnded = false, sawTransparency = false;
  while (at < bytes.length) {
    _require(at + 12 <= bytes.length, 'png-chunk', path);
    final length = data.getUint32(at);
    _require(length <= bytes.length - at - 12, 'png-chunk', path);
    final kind = String.fromCharCodes(Uint8List.sublistView(bytes, at + 4, at + 8));
    _require(kind.codeUnits.every((c) => (c >= 65 && c <= 90) || (c >= 97 && c <= 122)), 'png-chunk-type', path);
    _require(
      getCrc32(Uint8List.sublistView(bytes, at + 4, at + 8 + length)) == data.getUint32(at + 8 + length),
      'png-crc',
      path,
    );
    _require(!const {'acTL', 'fcTL', 'fdAT'}.contains(kind), 'png-animated', path);
    _require(kind != 'IHDR' || at == 8, 'png-duplicate-header', path);
    _require(
      bytes[at + 4] & 32 != 0 || const {'IHDR', 'PLTE', 'IDAT', 'IEND'}.contains(kind),
      'png-critical-chunk',
      path,
    );
    if (const {'iCCP', 'zTXt', 'iTXt', 'tEXt'}.contains(kind)) {
      metadataBytes += _pngMetadataSize(
        kind,
        Uint8List.sublistView(bytes, at + 8, at + 8 + length),
        packPngMetadataTotalCap - metadataBytes,
        path,
      );
    }
    if (kind == 'PLTE') {
      _require(
        !sawIdat &&
            !sawTransparency &&
            paletteEntries == 0 &&
            color != 0 &&
            color != 4 &&
            length > 0 &&
            length <= 768 &&
            length % 3 == 0,
        'png-palette',
        path,
      );
      paletteEntries = length ~/ 3;
      if (color == 3) _require(paletteEntries <= 1 << depth, 'png-palette', path);
    }
    if (kind == 'tRNS') {
      _require(
        !sawIdat &&
            !sawTransparency &&
            ((color == 0 && length == 2) ||
                (color == 2 && length == 6) ||
                (color == 3 && paletteEntries > 0 && length > 0 && length <= paletteEntries)),
        'png-transparency',
        path,
      );
      sawTransparency = true;
    }
    if (kind == 'IDAT') {
      _require(!idatEnded && (color != 3 || paletteEntries > 0), 'png-idat-order', path);
      sawIdat = true;
      idat.add(Uint8List.sublistView(bytes, at + 8, at + 8 + length));
    } else if (sawIdat) {
      idatEnded = true;
    }
    if (const {'IHDR', 'PLTE', 'tRNS', 'IDAT', 'IEND'}.contains(kind)) {
      rendering.add(Uint8List.sublistView(bytes, at, at + length + 12));
    }
    at += length + 12;
    if (kind == 'IEND') {
      _require(length == 0 && at == bytes.length, 'png-trailing', path);
      ended = true;
      break;
    }
  }
  _require(ended && sawIdat, 'png-truncated', path);
  final bitsPerPixel = channels[color]! * depth;
  final rows = <(int, int)>[]; // row byte count, pass height
  if (interlace == 0) {
    rows.add(((w * bitsPerPixel + 7) ~/ 8, h));
  } else {
    for (final pass in const [
      (0, 0, 8, 8),
      (4, 0, 8, 8),
      (0, 4, 4, 8),
      (2, 0, 4, 4),
      (0, 2, 2, 4),
      (1, 0, 2, 2),
      (0, 1, 1, 2),
    ]) {
      final (x, y, dx, dy) = pass;
      final pw = w <= x ? 0 : (w - x + dx - 1) ~/ dx;
      final ph = h <= y ? 0 : (h - y + dy - 1) ~/ dy;
      if (pw > 0 && ph > 0) rows.add(((pw * bitsPerPixel + 7) ~/ 8, ph));
    }
  }
  final expected = rows.fold<int>(0, (sum, row) => sum + (row.$1 + 1) * row.$2);
  final compressed = idat.takeBytes();
  final inflated = _pngZlib(compressed, expected, 'png', path, reserveFull: true);
  _require(inflated.length == expected, 'png-member-size', path);
  var rowStart = 0;
  for (final (stride, count) in rows) {
    for (var row = 0; row < count; row++) {
      _require(inflated[rowStart] <= 4, 'png-filter', path);
      rowStart += stride + 1;
    }
  }
  try {
    final decoded = image.PngDecoder().decode(rendering.takeBytes());
    _require(
      decoded != null && decoded.width == w && decoded.height == h && decoded.numFrames == 1,
      'png-decode',
      path,
    );
  } on PackValidationException {
    rethrow;
  } on Object {
    throw PackValidationException('png-decode', path);
  }
  return (w, h);
}

Uint8List _pngZlib(Uint8List compressed, int cap, String kind, String path, {bool reserveFull = false}) {
  _require(
    compressed.length >= 6 &&
        compressed[0] & 15 == 8 &&
        compressed[0] >> 4 <= 7 &&
        (compressed[0] * 256 + compressed[1]) % 31 == 0 &&
        compressed[1] & 32 == 0,
    '$kind-zlib-header',
    path,
  );
  final inflated = _inflateAtMost(
    Uint8List.sublistView(compressed, 2, compressed.length - 4),
    cap,
    kind,
    path,
    reserveFull: reserveFull,
  );
  _require(
    _adler32(inflated) == ByteData.sublistView(compressed).getUint32(compressed.length - 4),
    '$kind-adler',
    path,
  );
  return inflated;
}

int _pngMetadataSize(String kind, Uint8List data, int remaining, String path) {
  final keywordEnd = data.indexOf(0);
  _require(keywordEnd >= 1 && keywordEnd <= 79, 'png-metadata', path);
  var start = keywordEnd + 1;
  var compressed = false;
  if (kind == 'iCCP' || kind == 'zTXt') {
    _require(start < data.length && data[start] == 0, 'png-metadata', path);
    start++;
    compressed = true;
  } else if (kind == 'iTXt') {
    _require(start + 2 <= data.length && data[start] <= 1 && data[start + 1] == 0, 'png-metadata', path);
    compressed = data[start] == 1;
    start += 2;
    final languageEnd = data.indexOf(0, start);
    _require(languageEnd >= start, 'png-metadata', path);
    final translatedEnd = data.indexOf(0, languageEnd + 1);
    _require(translatedEnd > languageEnd, 'png-metadata', path);
    start = translatedEnd + 1;
  }
  final text = Uint8List.sublistView(data, start);
  if (!compressed) {
    _require(text.length <= remaining, 'png-metadata-total-size', path);
    return text.length;
  }
  final cap = remaining < packPngMetadataChunkCap ? remaining : packPngMetadataChunkCap;
  return _pngZlib(text, cap, 'png-metadata', path).length;
}

int _adler32(Uint8List bytes) {
  var a = 1, b = 0;
  for (var start = 0; start < bytes.length; start += 5552) {
    final stop = start + 5552 < bytes.length ? start + 5552 : bytes.length;
    for (var i = start; i < stop; i++) {
      a += bytes[i];
      b += a;
    }
    a %= 65521;
    b %= 65521;
  }
  return (b << 16) | a;
}

// Unicode data is trusted, generated, and versioned with the market checker.
final List<dynamic> _tables =
    jsonDecode(utf8.decode(ZLibDecoder().decodeBytes(base64Decode(packUnicodeData)))) as List<dynamic>;
Map<String, dynamic> get _decomp => _tables[0] as Map<String, dynamic>;
Map<String, dynamic> get _classes => _tables[1] as Map<String, dynamic>;
Map<String, dynamic> get _compositions => _tables[2] as Map<String, dynamic>;
Map<String, dynamic> get _folds => _tables[3] as Map<String, dynamic>;
int _class(int cp) => _classes['$cp'] as int? ?? 0;

void _decompose(int cp, List<int> target) {
  final syllable = cp - 0xac00;
  if (syllable >= 0 && syllable < 11172) {
    target.add(0x1100 + syllable ~/ 588);
    target.add(0x1161 + (syllable % 588) ~/ 28);
    if (syllable % 28 != 0) target.add(0x11a7 + syllable % 28);
  } else {
    final parts = _decomp['$cp'] as List<dynamic>?;
    if (parts == null) {
      target.add(cp);
    } else {
      for (final part in parts) {
        _decompose(part as int, target);
      }
    }
  }
}

int? _compose(int a, int b) {
  final l = a - 0x1100, v = b - 0x1161;
  if (l >= 0 && l < 19 && v >= 0 && v < 21) return 0xac00 + (l * 21 + v) * 28;
  final s = a - 0xac00, t = b - 0x11a7;
  if (s >= 0 && s < 11172 && s % 28 == 0 && t > 0 && t < 28) return a + t;
  return _compositions['$a,$b'] as int?;
}

/// Exactly Python 3.12's unicodedata.normalize('NFC', name).casefold().
/// This is an alias key only: the original spelling remains the file name.
String packNameAlias(String name) {
  if (name.codeUnits.every((unit) => unit <= 0x7f)) return name.toLowerCase();
  final decomposed = <int>[];
  for (final cp in name.runes) {
    _decompose(cp, decomposed);
  }
  // Stable canonical ordering with at most 255 classes. Sorting a long ZIP
  // name must not become quadratic in its number of combining characters.
  final ordered = <int>[];
  final marks = <int, List<int>>{};
  void flush() {
    for (final cc in marks.keys.toList()..sort()) {
      ordered.addAll(marks[cc]!);
    }
    marks.clear();
  }

  for (final cp in decomposed) {
    final cc = _class(cp);
    if (cc == 0) {
      flush();
      ordered.add(cp);
    } else {
      (marks[cc] ??= []).add(cp);
    }
  }
  flush();
  final composed = <int>[];
  var starter = -1, previousClass = 0;
  for (final cp in ordered) {
    final cc = _class(cp);
    final replacement = starter >= 0 && (previousClass == 0 || previousClass < cc)
        ? _compose(composed[starter], cp)
        : null;
    if (replacement != null) {
      composed[starter] = replacement;
    } else {
      if (cc == 0) starter = composed.length;
      composed.add(cp);
      previousClass = cc;
    }
  }
  return String.fromCharCodes([
    for (final cp in composed) ...((_folds['$cp'] as List<dynamic>?)?.cast<int>() ?? [cp]),
  ]);
}
