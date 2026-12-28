import 'dart:io';
import 'dart:typed_data';

import 'package:PiliPlus/pages/article/offline/wav_export.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List wav(List<int> samples, {int rate = 24000}) {
  final bytes = Uint8List(44 + samples.length);
  final data = ByteData.sublistView(bytes);
  bytes.setRange(0, 4, 'RIFF'.codeUnits);
  data.setUint32(4, bytes.length - 8, Endian.little);
  bytes.setRange(8, 16, 'WAVEfmt '.codeUnits);
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  data.setUint32(24, rate, Endian.little);
  data.setUint32(28, rate * 2, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  bytes.setRange(36, 40, 'data'.codeUnits);
  data.setUint32(40, samples.length, Endian.little);
  bytes.setRange(44, bytes.length, samples);
  return bytes;
}

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('wav-export-'));
  tearDown(() async => dir.delete(recursive: true));
  test('joins samples in order and writes a single correct header', () async {
    final one = await File('${dir.path}/one.wav')
        .writeAsBytes(wav([1, 2, 3, 4]));
    final two = await File('${dir.path}/two.wav').writeAsBytes(wav([5, 6]));
    final result = await joinPcmWav([one, two]);
    expect(result.sublist(44), [1, 2, 3, 4, 5, 6]);
    final data = ByteData.sublistView(result);
    expect(data.getUint32(4, Endian.little), result.length - 8);
    expect(data.getUint32(40, Endian.little), 6);
  });
  test('refuses mismatched sample rates and damaged files', () async {
    final one = await File('${dir.path}/one.wav').writeAsBytes(wav([1, 2]));
    final mismatch = await File('${dir.path}/other.wav')
        .writeAsBytes(wav([3, 4], rate: 48000));
    final bad = await File('${dir.path}/bad.wav').writeAsBytes([1, 2]);
    await expectLater(joinPcmWav([one, mismatch]), throwsStateError);
    await expectLater(joinPcmWav([bad]), throwsStateError);
    await expectLater(joinPcmWav([one], maxBytes: 1), throwsStateError);
  });
}
