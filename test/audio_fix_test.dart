import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kotor_mod_manager/src/mods/audio_fix.dart';
import 'package:kotor_mod_manager/src/mods/obb_mods.dart';
import 'package:kotor_mod_manager/src/mods/obb_test.dart';

/// [count] MPEG-1 layer III frames at 128 kbps, 44100 Hz (417 bytes each).
Uint8List mp3Frames(int count) {
  final out = BytesBuilder();
  for (var i = 0; i < count; i++) {
    final f = Uint8List(417);
    f.setAll(0, [0xFF, 0xFB, 0x90, 0x00]);
    for (var j = 4; j < f.length; j++) {
      f[j] = (i * 7 + j) & 0x7F;
    }
    out.add(f);
  }
  return out.toBytes();
}

/// A made-up PCM WAV header of [headerSize] bytes in front of [data].
Uint8List fakeHeader(Uint8List data, {int codec = 1, bool tidy = true, int headerSize = 58}) {
  final h = ByteData(headerSize);
  void text(int at, String s) {
    for (var i = 0; i < s.length; i++) {
      h.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  text(0, 'RIFF');
  h.setUint32(4, headerSize - 8 + data.length, Endian.little);
  text(8, 'WAVE');
  text(12, 'fmt ');
  h.setUint32(16, 18, Endian.little);
  h.setUint16(20, codec, Endian.little);
  h.setUint16(22, 1, Endian.little);
  h.setUint32(24, 22050, Endian.little);
  if (tidy) {
    text(38, 'fact');
    h.setUint32(42, 4, Endian.little);
    text(headerSize - 8, 'data');
    h.setUint32(headerSize - 4, data.length, Endian.little);
  } else {
    // A chunk length that runs past the file, as some PC headers have.
    text(38, 'junk');
    h.setUint32(42, 0x7FFFFFFF, Endian.little);
  }
  return Uint8List.fromList([...h.buffer.asUint8List(), ...data]);
}

void main() {
  test('frame length of a 128 kbps 44.1 kHz frame', () {
    expect(AudioFix.frameLength(Uint8List.fromList([0xFF, 0xFB, 0x90, 0x00]), 0), 417);
    expect(AudioFix.frameLength(Uint8List.fromList([0xFF, 0xFB, 0xF0, 0x00]), 0), isNull);
  });

  test('raw MP3 and real PCM are left alone', () {
    expect(AudioFix.mp3Start(mp3Frames(5)), isNull);
    expect(AudioFix.mp3Start(Uint8List.fromList([...'ID3'.codeUnits, 3, 0, 0, 0, 0, 0, 0, 0, 0])), isNull);
    expect(AudioFix.mp3Start(ObbTest.toneWav8(seconds: 1)), isNull);
  });

  test('finds MP3 behind a fake WAV header', () {
    final mp3 = mp3Frames(6);
    expect(AudioFix.mp3Start(fakeHeader(mp3)), 58);
    expect(AudioFix.mp3Start(fakeHeader(mp3, headerSize: 470)), 470);
    expect(AudioFix.mp3Start(fakeHeader(mp3, codec: 0x55)), 58);
    expect(AudioFix.mp3Start(fakeHeader(mp3, tidy: false, headerSize: 470)), 470);
  });

  test('prepare writes the MP3 without its header, and keeps raw files as they are', () async {
    final tmp = await Directory.systemTemp.createTemp('audio');
    addTearDown(() => tmp.delete(recursive: true));
    final mp3 = mp3Frames(30);
    final pc = File('${tmp.path}/pc.wav')..writeAsBytesSync(fakeHeader(mp3));
    final out = await AudioFix.prepare(pc, Directory('${tmp.path}/cache'), 'mod_abc');
    expect(out.path, isNot(pc.path));
    expect(out.readAsBytesSync(), mp3);
    final raw = File('${tmp.path}/raw.wav')..writeAsBytesSync(mp3);
    expect((await AudioFix.prepare(raw, Directory('${tmp.path}/cache'), 'x')).path, raw.path);
  });

  test('OBB names follow the game spelling and use .wav for MP3', () {
    final game = {
      'streammusic/mus_theme_cult.wav': 'StreamMusic/mus_theme_cult.wav',
      'streamwaves/end_m01aa/end_trask01_0.wav': 'streamwaves/end_m01aa/end_trask01_0.wav',
    };
    expect(ObbMods.obbNameOf('streammusic/mus_theme_cult.mp3', game), 'StreamMusic/mus_theme_cult.wav');
    expect(ObbMods.obbNameOf('streammusic/new_song.wav', game), 'StreamMusic/new_song.wav');
    expect(ObbMods.obbNameOf('streamwaves/end_m01aa/end_trask01_0.wav', game), 'streamwaves/end_m01aa/end_trask01_0.wav');
    expect(ObbMods.obbNameOf('streamsounds/x.wav', game), 'streamsounds/x.wav');
  });
}
