import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/services/metadata_provider.dart';
import 'package:flutter_test/flutter_test.dart';

MetadataProvider trackMetadata(LyricDto lyrics) => MetadataProvider(
  item: BaseItemDto(id: const BaseItemId('track'), type: 'Audio'),
  playbackInfo: PlaybackInfoResponse(),
  lyrics: lyrics,
);

void main() {
  test('removes leading LRC timestamps from plain lyrics and keeps line breaks', () {
    final source = LyricDto(
      lyrics: [
        LyricLine(text: '[02:01.01] First line'),
        LyricLine(text: '[02:02.25][03:03.375] Second line'),
        LyricLine(text: '[02:04]'),
        LyricLine(text: 'A line with [02:05.50] in its text'),
      ],
    );

    expect(trackMetadata(source).lyrics!.lyrics!.map((line) => line.text), [
      'First line',
      'Second line',
      '',
      'A line with [02:05.50] in its text',
    ]);
    expect(source.lyrics!.first.text, '[02:01.01] First line');
  });

  test('normalizes plain lyrics assigned after track metadata is loaded', () {
    final metadata = trackMetadata(LyricDto());
    metadata.lyrics = LyricDto(lyrics: [LyricLine(text: '[00:10.25] Next line')]);

    expect(metadata.lyrics!.lyrics!.single.text, 'Next line');
  });

  test('keeps server-timed lyrics and word cues intact', () {
    final source = LyricDto(
      lyrics: [
        LyricLine(text: '[00:01.25] Timed line', start: 12500000, cues: [LyricLineCue(position: 0, start: 12500000)]),
      ],
    );

    expect(trackMetadata(source).lyrics, same(source));
  });

  test('keeps ordinary bracketed lyrics and invalid timestamps', () {
    final source = LyricDto(
      lyrics: [
        LyricLine(text: '[Chorus] Sing along'),
        LyricLine(text: '[00:99.01] Ordinary text'),
      ],
    );

    expect(trackMetadata(source).lyrics, same(source));
  });
}
