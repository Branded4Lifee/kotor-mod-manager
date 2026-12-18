import 'dart:io';
import 'dart:typed_data';

/// Makes mod audio match what the Android game plays from its OBB.
///
/// The Android game keeps numbered music as plain 8-bit PCM WAV and named
/// music (menu, area and battle themes) as raw MP3 data under a .wav name.
/// Phone tests showed both kinds play under any music name.
///
/// PC mods often ship MP3 audio behind a short made-up WAV header, which
/// says PCM but is followed by MP3 frames. This finds where the MP3 starts
/// in such a file, so the header can be dropped and the game gets raw MP3,
/// the way it stores its own named tracks. Plain PCM and other real WAV
/// files are left as they are.
class AudioFix {
  /// How much of a file [mp3Start] needs to look at.
  static const headBytes = 8192;

  /// Where MP3 data starts in a file that hides it behind a WAV header, or
  /// null when the file is already raw MP3, a real WAV, or something else.
  static int? mp3Start(Uint8List head) {
    if (head.length < 12) return null;
    if (_isId3(head, 0) || _frameChain(head, 0)) return null; // already raw MP3
    if (!_tag(head, 0, 'RIFF') || !_tag(head, 8, 'WAVE')) return null;

    final b = ByteData.sublistView(head);
    var at = 12;
    int? codec;
    while (at + 8 <= head.length) {
      final len = b.getUint32(at + 4, Endian.little);
      if (_tag(head, at, 'fmt ') && at + 10 <= head.length) codec = b.getUint16(at + 8, Endian.little);
      if (_tag(head, at, 'data')) {
        final start = at + 8;
        if (start >= head.length) return null;
        if (_isId3(head, start) || _frameChain(head, start)) return start;
        if (codec == 0x55) return start; // MP3-in-WAV: the data block is MP3
        break;
      }
      if (len > head.length) break;
      at += 8 + len + (len & 1);
    }
    // A header that doesn't add up, with MP3 right after it. Only a
    // chain of real frames counts, so PCM data isn't mistaken for MP3.
    if (codec == 1 || codec == null) {
      for (var i = 12; i < head.length - 4 && i < 2048; i++) {
        if (_isId3(head, i)) return i;
        if (_frameChain(head, i, need: 3)) return i;
      }
    }
    return null;
  }

  /// Where the MP3 frames start once a tag block (ID3v2) at [at] is
  /// skipped. The game's own tracks carry no tag blocks.
  static int skipId3(Uint8List h, int at) {
    if (!_isId3(h, at) || at + 10 > h.length) return at;
    final size = (h[at + 6] & 0x7f) << 21 | (h[at + 7] & 0x7f) << 14 | (h[at + 8] & 0x7f) << 7 | (h[at + 9] & 0x7f);
    final footer = (h[at + 5] & 0x10) != 0 ? 10 : 0;
    return at + 10 + size + footer;
  }

  /// [src] as the game wants it: [src] itself, or a copy kept in
  /// [cacheDir] under [id] with any fake WAV header and MP3 tag blocks
  /// (ID3v2 at the start, ID3v1 at the end) taken off.
  static Future<File> prepare(File src, Directory cacheDir, String id) async {
    final length = await src.length();
    final raf = await src.open();
    Uint8List head;
    Uint8List tail = Uint8List(0);
    try {
      head = await raf.read(headBytes);
      if (length >= 128) {
        await raf.setPosition(length - 128);
        tail = await raf.read(128);
      }
    } finally {
      await raf.close();
    }
    var start = mp3Start(head);
    final raw = start == null && (_isId3(head, 0) || _frameChain(head, 0));
    if (start == null && !raw) return src;
    start = skipId3(head, start ?? 0);
    var end = length;
    if (_tag(tail, 0, 'TAG')) end -= 128;
    if (start >= end) return src;
    if (start == 0 && end == length) return src;
    await cacheDir.create(recursive: true);
    final out = File('${cacheDir.path}/$id.mp3.wav');
    if (await out.exists() && await out.length() == end - start) return out;
    final sink = out.openWrite();
    try {
      await sink.addStream(src.openRead(start, end));
    } finally {
      await sink.close();
    }
    return out;
  }

  static bool _tag(Uint8List h, int at, String t) {
    if (at + t.length > h.length) return false;
    for (var i = 0; i < t.length; i++) {
      if (h[at + i] != t.codeUnitAt(i)) return false;
    }
    return true;
  }

  static bool _isId3(Uint8List h, int at) => _tag(h, at, 'ID3') && at + 4 <= h.length && h[at + 3] < 5;

  static const _rates1 = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320];
  static const _rates2 = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160];
  static const _samples = {
    3: [44100, 48000, 32000], // MPEG 1
    2: [22050, 24000, 16000], // MPEG 2
    0: [11025, 12000, 8000], // MPEG 2.5
  };

  /// The length of the MPEG layer III frame at [at], or null if there isn't
  /// a valid frame header there.
  static int? frameLength(Uint8List h, int at) {
    if (at + 4 > h.length) return null;
    if (h[at] != 0xFF || (h[at + 1] & 0xE0) != 0xE0) return null;
    final version = (h[at + 1] >> 3) & 3;
    final layer = (h[at + 1] >> 1) & 3;
    final rateIndex = h[at + 2] >> 4;
    final srIndex = (h[at + 2] >> 2) & 3;
    final pad = (h[at + 2] >> 1) & 1;
    if (version == 1 || layer != 1 || rateIndex == 0 || rateIndex == 15 || srIndex == 3) return null;
    final kbps = (version == 3 ? _rates1 : _rates2)[rateIndex];
    final sr = _samples[version]![srIndex];
    return (version == 3 ? 144000 : 72000) * kbps ~/ sr + pad;
  }

  /// True when frames start at [at] and follow each other [need] times, or
  /// run to the end of what was read.
  static bool _frameChain(Uint8List h, int at, {int need = 2}) {
    var p = at;
    for (var n = 0; n < need; n++) {
      final len = frameLength(h, p);
      if (len == null) return false;
      p += len;
      if (p >= h.length) return n > 0;
    }
    return true;
  }
}
