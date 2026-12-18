import 'dart:convert';
import 'dart:typed_data';

/// KOTOR's packed texture format (.tpc), read with our own code.
///
/// Layout as used here:
/// - 128-byte header: u32 size of the top image when compressed (0 when
///   not), f32 (unused here), u16 width, u16 height, u8 pixel type,
///   u8 number of mip levels, then padding.
/// - Pixel type 1 is grey, 2 is RGB (DXT1 when compressed), 4 is RGBA
///   (DXT5 when compressed).
/// - Image data: every mip level of each face in turn. A cube map is six
///   square faces, so its height is six times its width.
/// - Anything after the image data is the texture's TXI text.
class TpcImage {
  TpcImage._(this.width, this.height, this.hasAlpha, this.pixels, this.txi);

  final int width;
  final int height;

  /// True when the texture keeps an alpha channel (RGBA or DXT5).
  final bool hasAlpha;

  /// Top mip level, RGBA, rows in file order.
  final Uint8List pixels;

  /// The TXI text stored after the image data, or empty.
  final String txi;

  static const headerSize = 128;

  factory TpcImage.read(Uint8List bytes) {
    if (bytes.length < headerSize) throw const FormatException('Too short to be a TPC texture');
    final d = ByteData.sublistView(bytes);
    final dataSize = d.getUint32(0, Endian.little);
    final width = d.getUint16(8, Endian.little);
    final height = d.getUint16(10, Endian.little);
    final type = bytes[12];
    final mips = bytes[13] == 0 ? 1 : bytes[13];
    if (width == 0 || height == 0) throw const FormatException('TPC texture has no size');
    final compressed = dataSize != 0;

    final int Function(int w, int h) levelSize;
    final bool alpha;
    if (compressed) {
      final block = switch (type) {
        2 => 8,
        4 => 16,
        _ => throw FormatException('TPC compression type $type isn\'t known'),
      };
      alpha = type == 4;
      levelSize = (w, h) => ((w + 3) ~/ 4) * ((h + 3) ~/ 4) * block;
    } else {
      final bpp = switch (type) {
        1 => 1,
        2 => 3,
        4 => 4,
        _ => throw FormatException('TPC pixel type $type isn\'t known'),
      };
      alpha = type == 4;
      levelSize = (w, h) => w * h * bpp;
    }

    // A cube map: six square faces, each with its own mip levels.
    final faces = height == width * 6 ? 6 : 1;
    final faceH = height ~/ faces;
    var chain = 0;
    for (var i = 0, w = width, h = faceH; i < mips; i++) {
      chain += levelSize(w, h);
      w = w > 1 ? w >> 1 : 1;
      h = h > 1 ? h >> 1 : 1;
    }
    final top = levelSize(width, faceH);
    if (headerSize + top * faces > bytes.length) throw const FormatException('TPC texture is cut short');

    final pixels = Uint8List(width * height * 4);
    for (var f = 0; f < faces; f++) {
      final start = headerSize + f * chain;
      final src = Uint8List.sublistView(bytes, start, start + top);
      final out = Uint8List.sublistView(pixels, f * width * faceH * 4, (f + 1) * width * faceH * 4);
      if (compressed) {
        _decodeDxt(src, width, faceH, type == 4, out);
      } else {
        _expand(src, width * faceH, type, out);
      }
    }

    var end = headerSize + chain * faces;
    if (end > bytes.length) end = bytes.length;
    final tail = bytes.sublist(end);
    return TpcImage._(width, height, alpha, pixels, _txiText(tail));
  }

  /// The image as an uncompressed TGA: 32-bit when it has alpha, else 24-bit.
  /// Rows keep their file order and the TGA says its first row is the
  /// bottom one, the way the game reads both formats.
  Uint8List toTga() => Tga.encode(width, height, pixels, alpha: hasAlpha);

  static void _expand(Uint8List src, int count, int type, Uint8List out) {
    for (var i = 0; i < count; i++) {
      final o = i * 4;
      switch (type) {
        case 1:
          out[o] = out[o + 1] = out[o + 2] = src[i];
          out[o + 3] = 255;
        case 2:
          out[o] = src[i * 3];
          out[o + 1] = src[i * 3 + 1];
          out[o + 2] = src[i * 3 + 2];
          out[o + 3] = 255;
        default:
          out.setRange(o, o + 4, src, i * 4);
      }
    }
  }

  /// Decodes DXT1 (8-byte blocks) or DXT5 (16-byte blocks) into RGBA.
  static void _decodeDxt(Uint8List src, int width, int height, bool dxt5, Uint8List out) {
    final bw = (width + 3) ~/ 4;
    final bh = (height + 3) ~/ 4;
    final blockSize = dxt5 ? 16 : 8;
    final colors = Uint8List(16);
    final alphas = Uint8List(8);
    var p = 0;
    for (var by = 0; by < bh; by++) {
      for (var bx = 0; bx < bw; bx++, p += blockSize) {
        if (p + blockSize > src.length) return;
        var c = p;
        int alphaBits = 0;
        if (dxt5) {
          final a0 = src[p], a1 = src[p + 1];
          alphas[0] = a0;
          alphas[1] = a1;
          if (a0 > a1) {
            for (var i = 1; i < 7; i++) {
              alphas[i + 1] = (((7 - i) * a0 + i * a1) / 7).round();
            }
          } else {
            for (var i = 1; i < 5; i++) {
              alphas[i + 1] = (((5 - i) * a0 + i * a1) / 5).round();
            }
            alphas[6] = 0;
            alphas[7] = 255;
          }
          for (var i = 0; i < 6; i++) {
            alphaBits |= src[p + 2 + i] << (8 * i);
          }
          c = p + 8;
        }
        final c0 = src[c] | (src[c + 1] << 8);
        final c1 = src[c + 2] | (src[c + 3] << 8);
        _rgb565(c0, colors, 0);
        _rgb565(c1, colors, 4);
        colors[3] = colors[7] = 255;
        if (dxt5 || c0 > c1) {
          for (var k = 0; k < 3; k++) {
            colors[8 + k] = ((2 * colors[k] + colors[4 + k]) / 3).round();
            colors[12 + k] = ((colors[k] + 2 * colors[4 + k]) / 3).round();
          }
          colors[11] = colors[15] = 255;
        } else {
          for (var k = 0; k < 3; k++) {
            colors[8 + k] = ((colors[k] + colors[4 + k]) / 2).round();
            colors[12 + k] = 0;
          }
          colors[11] = 255;
          colors[15] = 0;
        }
        final bits = src[c + 4] | (src[c + 5] << 8) | (src[c + 6] << 16) | (src[c + 7] << 24);
        for (var py = 0; py < 4; py++) {
          final y = by * 4 + py;
          if (y >= height) break;
          for (var px = 0; px < 4; px++) {
            final x = bx * 4 + px;
            if (x >= width) continue;
            final i = py * 4 + px;
            final ci = (bits >> (2 * i)) & 3;
            final o = (y * width + x) * 4;
            out[o] = colors[ci * 4];
            out[o + 1] = colors[ci * 4 + 1];
            out[o + 2] = colors[ci * 4 + 2];
            out[o + 3] = dxt5 ? alphas[(alphaBits >> (3 * i)) & 7] : colors[ci * 4 + 3];
          }
        }
      }
    }
  }

  static void _rgb565(int v, Uint8List out, int at) {
    final r = (v >> 11) & 31, g = (v >> 5) & 63, b = v & 31;
    out[at] = (r << 3) | (r >> 2);
    out[at + 1] = (g << 2) | (g >> 4);
    out[at + 2] = (b << 3) | (b >> 2);
  }

  /// TXI text is plain ASCII; anything else after the image is ignored.
  static String _txiText(Uint8List tail) {
    var end = tail.length;
    while (end > 0 && (tail[end - 1] == 0 || tail[end - 1] == 32)) {
      end--;
    }
    if (end == 0) return '';
    final body = tail.sublist(0, end);
    if (body.any((b) => b > 126 || (b < 32 && b != 9 && b != 10 && b != 13))) return '';
    return latin1.decode(body).trim();
  }
}

/// Uncompressed TGA files.
class Tga {
  /// [rgba] holds rows in file order; the header says the first row is the
  /// bottom one.
  static Uint8List encode(int width, int height, Uint8List rgba, {required bool alpha}) {
    final bpp = alpha ? 4 : 3;
    final out = Uint8List(18 + width * height * bpp);
    out[2] = 2; // uncompressed true colour
    out[12] = width & 255;
    out[13] = width >> 8;
    out[14] = height & 255;
    out[15] = height >> 8;
    out[16] = bpp * 8;
    out[17] = alpha ? 8 : 0;
    var o = 18;
    for (var i = 0; i < width * height; i++) {
      out[o++] = rgba[i * 4 + 2];
      out[o++] = rgba[i * 4 + 1];
      out[o++] = rgba[i * 4];
      if (alpha) out[o++] = rgba[i * 4 + 3];
    }
    return out;
  }

  /// Unpacks a run-length coded TGA (type 9, 10 or 11) into the matching
  /// uncompressed type, keeping its header, rows and colour depth. Returns
  /// null for a TGA that isn't run-length coded or can't be read.
  static Uint8List? unpackRle(Uint8List bytes) {
    if (bytes.length < 18) return null;
    final type = bytes[2];
    if (type != 9 && type != 10 && type != 11) return null;
    final idLen = bytes[0];
    final mapType = bytes[1];
    final mapLen = bytes[5] | (bytes[6] << 8);
    final mapBits = bytes[7];
    final width = bytes[12] | (bytes[13] << 8);
    final height = bytes[14] | (bytes[15] << 8);
    final bpp = (bytes[16] + 7) ~/ 8;
    if (bpp == 0 || width == 0 || height == 0) return null;
    final head = 18 + idLen + (mapType == 1 ? mapLen * ((mapBits + 7) ~/ 8) : 0);
    if (head > bytes.length) return null;
    final total = width * height * bpp;
    final out = Uint8List(head + total);
    out.setRange(0, head, bytes);
    out[2] = type - 8;
    var src = head;
    var dst = head;
    while (dst < out.length) {
      if (src >= bytes.length) return null;
      final packet = bytes[src++];
      final count = (packet & 127) + 1;
      if (packet & 128 != 0) {
        if (src + bpp > bytes.length) return null;
        for (var i = 0; i < count && dst < out.length; i++) {
          out.setRange(dst, dst + bpp, bytes, src);
          dst += bpp;
        }
        src += bpp;
      } else {
        final n = count * bpp;
        if (src + n > bytes.length) return null;
        final take = (dst + n > out.length) ? out.length - dst : n;
        out.setRange(dst, dst + take, bytes, src);
        dst += take;
        src += n;
      }
    }
    return out;
  }
}
