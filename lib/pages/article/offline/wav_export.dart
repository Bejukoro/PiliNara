import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Joins compatible PCM WAV streams by copying samples, never by appending
/// complete WAV files. Rejects mismatched formats and corrupt RIFF chunks.
Future<Uint8List> joinPcmWav(
  List<File> files, {
  int maxBytes = 200 * 1024 * 1024,
}) async {
  if (files.isEmpty) throw StateError('没有可导出的音频');
  final samples = BytesBuilder(copy: false);
  List<int>? format;
  var total = 0;
  for (final file in files) {
    final size = await file.length();
    if (size > maxBytes || total + size > maxBytes)
      throw StateError('音频过大，请使用较短的专栏');
    final bytes = await file.readAsBytes();
    if (bytes.length < 12 ||
        ascii.decode(bytes.sublist(0, 4), allowInvalid: true) != 'RIFF' ||
        ascii.decode(bytes.sublist(8, 12), allowInvalid: true) != 'WAVE') {
      throw StateError('仅支持 PCM WAV 音频，无法合并此格式');
    }
    final data = ByteData.sublistView(bytes);
    var cursor = 12;
    List<int>? currentFormat;
    Uint8List? payload;
    while (cursor + 8 <= bytes.length) {
      final name = ascii.decode(
        bytes.sublist(cursor, cursor + 4),
        allowInvalid: true,
      );
      final length = data.getUint32(cursor + 4, Endian.little);
      final start = cursor + 8;
      if (start + length > bytes.length) throw StateError('音频文件不完整');
      if (name == 'fmt ') {
        if (length < 16 || data.getUint16(start, Endian.little) != 1 ||
            data.getUint16(start + 14, Endian.little) != 16) {
          throw StateError('仅支持 16 位 PCM WAV 音频');
        }
        currentFormat = bytes.sublist(start, start + 16);
      } else if (name == 'data') {
        payload = Uint8List.sublistView(bytes, start, start + length);
      }
      cursor = start + length + (length & 1);
    }
    if (currentFormat == null || payload == null)
      throw StateError('音频文件缺少格式或数据');
    if (payload.length.isOdd) throw StateError('音频数据不完整');
    if (format != null &&
        !List.generate(
          16,
          (i) => format![i] == currentFormat![i],
        ).every((v) => v)) {
      throw StateError('各片段音频格式不一致，无法直接合并');
    }
    format = currentFormat;
    total += payload.length;
    if (total > maxBytes) throw StateError('音频过大，请使用较短的专栏');
    samples.add(payload);
  }
  final header = Uint8List(44);
  final data = ByteData.sublistView(header);
  header.setRange(0, 4, ascii.encode('RIFF'));
  data.setUint32(4, 36 + total, Endian.little);
  header.setRange(8, 12, ascii.encode('WAVE'));
  header.setRange(12, 16, ascii.encode('fmt '));
  data.setUint32(16, 16, Endian.little);
  header.setRange(20, 36, format!);
  header.setRange(36, 40, ascii.encode('data'));
  data.setUint32(40, total, Endian.little);
  return (BytesBuilder(copy: false)
        ..add(header)
        ..add(samples.takeBytes()))
      .takeBytes();
}
