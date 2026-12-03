import 'package:clipious/settings/models/db/video_filter.dart';
import 'package:clipious/videos/models/dearrow.dart';
import 'package:logging/logging.dart';

import '../videos/models/video.dart';

var log = Logger('Video post process');
const privateVideoString = Video.privatePlaceholderTitle;

Future<List<Video>> postProcessVideos(List<Video> toProcess,
    {bool enrichResults = true}) async {
  final start = DateTime.now();
  var videos =
      toProcess.where((video) => video.title != privateVideoString).toList();
  try {
    videos = await VideoFilter.filterVideos(videos);
    if (enrichResults) videos = await DeArrow.processVideos(videos);

    log.fine(
        'Video post-processing took ${DateTime.now().difference(start).inMilliseconds}ms for ${toProcess.length} videos');
  } catch (err) {
    log.severe('Issue while running post process', err);
  }
  return videos;
}
