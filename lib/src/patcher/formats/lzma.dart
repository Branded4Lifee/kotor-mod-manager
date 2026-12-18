import 'dart:typed_data';

import 'binary.dart';

/// Our own LZMA (LZMA1) decoder, written from the published format: a range
/// coder, adaptive bit probabilities, literal and match coding. The Android
/// port packs its BIF archives as .bzf files whose resources are LZMA
/// streams, so the base-file copy needs this.
class Lzma {
  /// Decodes an LZMA stream with properties [lc], [lp], [pb] starting at
  /// [start]. Stops after [outSize] bytes, or at the end marker or the end
  /// of input when [outSize] is null.
  static Uint8List decode(Uint8List input, {int start = 0, int? outSize, int lc = 3, int lp = 0, int pb = 2}) {
    return _Decoder(input, start, lc, lp, pb).run(outSize);
  }

  /// Decodes a stream that begins with the 5-byte properties header
  /// (properties byte, then dictionary size). With [sizeField] the header
  /// also carries the 8-byte uncompressed size (the ".lzma" file layout).
  static Uint8List decodeWithHeader(Uint8List input, {int start = 0, int? outSize, bool sizeField = false}) {
    final props = splitProps(input[start]);
    var size = outSize;
    var pos = start + 5;
    if (sizeField) {
      var s = 0;
      var known = false;
      for (var i = 7; i >= 0; i--) {
        final b = input[pos + i];
        if (b != 0xff) known = true;
        s = (s << 8) | b;
      }
      if (known) size ??= s;
      pos += 8;
    }
    return decode(input, start: pos, outSize: size, lc: props.lc, lp: props.lp, pb: props.pb);
  }

  static ({int lc, int lp, int pb}) splitProps(int d) {
    if (d >= 9 * 5 * 5) throw FormatException2('Bad LZMA properties byte $d');
    return (lc: d % 9, lp: (d ~/ 9) % 5, pb: d ~/ 45);
  }
}

class _Decoder {
  _Decoder(this._in, this._pos, this.lc, this.lp, this.pb)
      : _literal = Uint16List(0x300 << (lc + lp))..fillRange(0, 0x300 << (lc + lp), 1024);

  final Uint8List _in;
  int _pos;
  final int lc, lp, pb;

  int _range = 0xFFFFFFFF;
  int _code = 0;

  final Uint16List _literal;
  final _isMatch = _probs(12 << 4);
  final _isRep = _probs(12);
  final _isRepG0 = _probs(12);
  final _isRepG1 = _probs(12);
  final _isRepG2 = _probs(12);
  final _isRep0Long = _probs(12 << 4);
  final _posSlot = [for (var i = 0; i < 4; i++) _probs(64)];
  final _posSpecial = _probs(115);
  final _align = _probs(16);
  final _len = _LenDecoder();
  final _repLen = _LenDecoder();

  static Uint16List _probs(int n) => Uint16List(n)..fillRange(0, n, 1024);

  int _byte() {
    if (_pos >= _in.length) throw const _InputEnd();
    return _in[_pos++];
  }

  int bit(Uint16List probs, int i) {
    final p = probs[i];
    final bound = (_range >>> 11) * p;
    int result;
    if (_code < bound) {
      _range = bound;
      probs[i] = p + ((2048 - p) >> 5);
      result = 0;
    } else {
      _range -= bound;
      _code -= bound;
      probs[i] = p - (p >> 5);
      result = 1;
    }
    if (_range < 0x1000000) {
      _range = (_range << 8) & 0xFFFFFFFF;
      _code = ((_code << 8) | _byte()) & 0xFFFFFFFF;
    }
    return result;
  }

  int direct(int count) {
    var result = 0;
    for (var i = 0; i < count; i++) {
      _range >>>= 1;
      var b = 0;
      if (_code >= _range) {
        _code -= _range;
        b = 1;
      }
      result = (result << 1) | b;
      if (_range < 0x1000000) {
        _range = (_range << 8) & 0xFFFFFFFF;
        _code = ((_code << 8) | _byte()) & 0xFFFFFFFF;
      }
    }
    return result;
  }

  int tree(Uint16List probs, int bits, [int base = 0]) {
    var m = 1;
    for (var i = 0; i < bits; i++) {
      m = (m << 1) + bit(probs, base + m);
    }
    return m - (1 << bits);
  }

  int reverseTree(Uint16List probs, int bits, [int base = 0]) {
    var m = 1;
    var symbol = 0;
    for (var i = 0; i < bits; i++) {
      final b = bit(probs, base + m);
      m = (m << 1) + b;
      symbol |= b << i;
    }
    return symbol;
  }

  Uint8List run(int? outSize) {
    if (_byte() != 0) throw FormatException2('Bad LZMA stream start');
    for (var i = 0; i < 4; i++) {
      _code = (_code << 8) | _byte();
    }
    if (_code == _range) throw FormatException2('Bad LZMA stream start');

    var out = Uint8List(outSize ?? 1 << 16);
    var n = 0;
    void put(int b) {
      if (n == out.length) {
        final grown = Uint8List(out.length * 2)..setRange(0, n, out);
        out = grown;
      }
      out[n++] = b;
    }

    var state = 0;
    var rep0 = 0, rep1 = 0, rep2 = 0, rep3 = 0;
    final pbMask = (1 << pb) - 1;
    final lpMask = (1 << lp) - 1;

    try {
      while (outSize == null || n < outSize) {
        final posState = n & pbMask;
        if (bit(_isMatch, (state << 4) + posState) == 0) {
          final prev = n > 0 ? out[n - 1] : 0;
          final base = 0x300 * (((n & lpMask) << lc) + (prev >> (8 - lc)));
          var symbol = 1;
          if (state >= 7) {
            if (rep0 >= n) throw FormatException2('Bad LZMA distance');
            var match = out[n - rep0 - 1];
            while (symbol < 0x100) {
              final matchBit = (match >> 7) & 1;
              match = (match << 1) & 0xff;
              final b = bit(_literal, base + ((1 + matchBit) << 8) + symbol);
              symbol = (symbol << 1) | b;
              if (matchBit != b) break;
            }
          }
          while (symbol < 0x100) {
            symbol = (symbol << 1) | bit(_literal, base + symbol);
          }
          put(symbol & 0xff);
          state = state < 4 ? 0 : (state < 10 ? state - 3 : state - 6);
          continue;
        }

        int len;
        if (bit(_isRep, state) == 1) {
          if (n == 0) throw FormatException2('Bad LZMA stream');
          if (bit(_isRepG0, state) == 0) {
            if (bit(_isRep0Long, (state << 4) + posState) == 0) {
              state = state < 7 ? 9 : 11;
              put(out[n - rep0 - 1]);
              continue;
            }
          } else {
            int dist;
            if (bit(_isRepG1, state) == 0) {
              dist = rep1;
            } else {
              if (bit(_isRepG2, state) == 0) {
                dist = rep2;
              } else {
                dist = rep3;
                rep3 = rep2;
              }
              rep2 = rep1;
            }
            rep1 = rep0;
            rep0 = dist;
          }
          len = _repLen.decode(this, posState);
          state = state < 7 ? 8 : 11;
        } else {
          rep3 = rep2;
          rep2 = rep1;
          rep1 = rep0;
          len = _len.decode(this, posState);
          state = state < 7 ? 7 : 10;
          rep0 = _distance(len);
          if (rep0 == 0xFFFFFFFF) break; // end marker
        }
        if (rep0 >= n) throw FormatException2('Bad LZMA distance');
        var count = len + 2;
        if (outSize != null && n + count > outSize) count = outSize - n;
        for (var i = 0; i < count; i++) {
          put(out[n - rep0 - 1]);
        }
      }
    } on _InputEnd {
      if (outSize != null) throw FormatException2('LZMA data ends early');
    }
    return outSize == null || n != out.length ? Uint8List.sublistView(out, 0, n) : out;
  }

  int _distance(int len) {
    final lenState = len < 3 ? len : 3;
    final slot = tree(_posSlot[lenState], 6);
    if (slot < 4) return slot;
    final directBits = (slot >> 1) - 1;
    var dist = (2 | (slot & 1)) << directBits;
    if (slot < 14) {
      dist += reverseTree(_posSpecial, directBits, dist - slot);
    } else {
      dist += direct(directBits - 4) << 4;
      dist += reverseTree(_align, 4);
    }
    return dist & 0xFFFFFFFF;
  }
}

class _LenDecoder {
  final _choice = _Decoder._probs(2);
  final _low = [for (var i = 0; i < 16; i++) _Decoder._probs(8)];
  final _mid = [for (var i = 0; i < 16; i++) _Decoder._probs(8)];
  final _high = _Decoder._probs(256);

  int decode(_Decoder d, int posState) {
    if (d.bit(_choice, 0) == 0) return d.tree(_low[posState], 3);
    if (d.bit(_choice, 1) == 0) return 8 + d.tree(_mid[posState], 3);
    return 16 + d.tree(_high, 8);
  }
}

class _InputEnd implements Exception {
  const _InputEnd();
}
