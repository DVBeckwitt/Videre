import 'package:clipious/globals.dart';
import 'package:clipious/settings/models/db/video_filter.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final clip = Video(
      videoId: 'clipA',
      title: 'Clip 100',
      author: 'Author',
      authorId: '/channel/creator',
      lengthSeconds: 180);

  test('bad patterns cannot block valid filters or break pagination', () async {
    db = await SembastSqfDb.createInMemory();
    addTearDown(db.close);
    final valid = VideoFilter(value: r'^clip\s+\d+$')..hideFromFeed = true;
    await db.saveFilter(VideoFilter(value: '['));
    await db.saveFilter(valid);
    final page = await VideoFilter.filterVideos(
        [clip, Video(videoId: 'clipB', title: 'Another title')]);
    expect(page.map((row) => row.videoId), ['clipA', 'clipB']);
    expect(page.first.matchedFilters.map((rule) => rule.uuid), [valid.uuid]);
    expect(page.first.filterHide, isTrue);
    expect(page.last.filtered, isFalse);
    expect(page.last.filterHide, isFalse);
  });

  test('invalid negative patterns never hide unknown channels or titles', () {
    final rule = VideoFilter(value: '[')
      ..operation = FilterOperation.notContain;
    expect(rule.filterVideo(clip), isFalse);
    rule.type = FilterType.channelName;
    expect(rule.filterVideo(clip), isFalse);
    expect(rule.filterVideo(Video(videoId: 'unknown')), isFalse);
    rule.value = 'author';
    expect(rule.filterVideo(clip), isFalse);
    rule.value = 'other';
    expect(rule.filterVideo(clip), isTrue);
    rule.value = '[';
    expect(rule.filterVideo(clip), isFalse);
  });

  test('bad lengths do not hide videos or change strict integer boundaries',
      () {
    final rule = VideoFilter(value: '1m')
      ..type = FilterType.length
      ..operation = FilterOperation.higherThan;
    expect(rule.filterVideo(clip), isFalse);
    rule.value = '180';
    expect(rule.filterVideo(clip), isFalse);
    rule.value = '179';
    expect(rule.filterVideo(clip), isTrue);
    rule.operation = FilterOperation.lowerThan;
    expect(rule.filterVideo(clip), isFalse);
    rule.value = '181';
    expect(rule.filterVideo(clip), isTrue);
  });

  test('channel scope compares both raw and path IDs for hide-all', () {
    final rule = VideoFilter(value: '', channelId: '/channel/creator')
      ..filterAll = true;
    expect(rule.filterVideo(clip), isTrue);
    expect(rule.filterVideo(clip.copyWith(authorId: 'creator')), isTrue);
    expect(rule.filterVideo(clip.copyWith(authorId: 'other')), isFalse);
    rule.channelId = 'creator';
    expect(rule.filterVideo(clip), isTrue);
  });

  test('the first and last seconds of a scheduled day are inclusive', () {
    final rule = VideoFilter(value: 'Clip')
      ..startTime = '08:00:00'
      ..endTime = '08:01:00'
      ..daysOfWeek = const [DateTime.monday];
    final start = DateTime(2026, 12, 21, 8);
    expect(rule.isTimeAllowed(start.subtract(const Duration(milliseconds: 1))),
        isTrue);
    expect(rule.isTimeAllowed(start), isFalse);
    expect(rule.isTimeAllowed(start.add(const Duration(milliseconds: 60999))),
        isFalse);
    expect(rule.isTimeAllowed(start.add(const Duration(seconds: 61))), isTrue);
    expect(rule.isTimeAllowed(start.add(const Duration(days: 1))), isTrue);
    rule.daysOfWeek = [];
    expect(rule.isTimeAllowed(start.add(const Duration(days: 1))), isFalse);
  });

  test('an unreadable schedule cannot block the whole result page', () {
    final rule = VideoFilter(value: 'Clip')..startTime = '07:invalid';
    expect(rule.filterVideo(clip), isFalse);
    rule.startTime = defaultStartTime;
    rule.endTime = '25:02:20';
    expect(rule.filterVideo(clip), isFalse);
    rule.endTime = defaultEndTime;
    expect(rule.filterVideo(clip), isTrue);
  });
}
