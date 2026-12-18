import 'dart:typed_data';

import 'binary.dart';

/// One line of a talk table.
class TlkEntry {
  TlkEntry(this.text, {this.sound = '', this.soundLength = 0, this.flags, this.volumeVariance = 0, this.pitchVariance = 0});

  String text;
  String sound;
  double soundLength;
  int volumeVariance;
  int pitchVariance;

  /// Stored flags; when null they are worked out from the fields
  /// (1 = has text, 2 = has sound, 4 = has sound length).
  int? flags;

  int get effectiveFlags => flags ?? ((text.isNotEmpty ? 1 : 0) | (sound.isNotEmpty ? 2 : 0) | (soundLength != 0 ? 4 : 0));

  TlkEntry copy() => TlkEntry(text,
      sound: sound, soundLength: soundLength, flags: flags, volumeVariance: volumeVariance, pitchVariance: pitchVariance);
}

/// A talk table (dialog.tlk or a mod's append.tlk). A line's number in
/// [entries] is its StrRef.
class Tlk {
  Tlk({this.language = 0, List<TlkEntry>? entries}) : entries = entries ?? [];

  int language;
  final List<TlkEntry> entries;

  static const _headerSize = 20;
  static const _entrySize = 40;

  /// Adds a line and returns its StrRef.
  int append(TlkEntry e) {
    entries.add(e);
    return entries.length - 1;
  }

  static Tlk read(Uint8List bytes) {
    final sig = readSignature(bytes);
    if (sig.type != 'TLK ' || sig.version != 'V3.0') throw FormatException2('Not a TLK V3.0 file');
    final r = ByteReader(bytes)..pos = 8;
    final language = r.u32();
    final count = r.u32();
    final textStart = r.u32();
    final out = Tlk(language: language);
    for (var i = 0; i < count; i++) {
      r.pos = _headerSize + i * _entrySize;
      final flags = r.u32();
      final sound = r.fixed(16);
      final vol = r.u32();
      final pitch = r.u32();
      final off = r.u32();
      final size = r.u32();
      final len = r.f32();
      final text = size == 0 ? '' : decodeText((ByteReader(bytes)..pos = textStart + off).take(size));
      out.entries.add(TlkEntry(text, sound: sound, soundLength: len, flags: flags, volumeVariance: vol, pitchVariance: pitch));
    }
    return out;
  }

  Uint8List write() {
    final textStart = _headerSize + entries.length * _entrySize;
    final w = ByteWriter()
      ..text('TLK V3.0')
      ..u32(language)
      ..u32(entries.length)
      ..u32(textStart);
    final texts = ByteWriter();
    for (final e in entries) {
      final raw = encodeText(e.text);
      w
        ..u32(e.effectiveFlags)
        ..fixed(e.sound, 16)
        ..u32(e.volumeVariance)
        ..u32(e.pitchVariance)
        ..u32(raw.isEmpty ? 0 : texts.length)
        ..u32(raw.length)
        ..f32(e.soundLength);
      texts.bytes(raw);
    }
    w.bytes(texts.toBytes());
    return w.toBytes();
  }
}
