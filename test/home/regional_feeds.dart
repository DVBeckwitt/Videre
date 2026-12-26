import 'dart:async';

import 'package:clipious/globals.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/videos/models/video.dart';

class RegionalFeeds extends Service {
  @override
  Future<bool> isLoggedIn() async => false;

  final countries = <String>[];
  final canada = Completer<List<Video>>();
  int popularRequests = 0;

  @override
  Future<List<Video>> getTrending(
      {String? type, bool enrichResults = true}) async {
    final country = db.getSettings(browsingCountry)?.value ?? 'US';
    countries.add(country);
    if (country == 'CA') return canada.future;
    return [
      Video(
          videoId: 'trending-$country',
          title: 'Trending in $country',
          author: 'Creator')
    ];
  }

  @override
  Future<List<Video>> getPopular({bool enrichResults = true}) async {
    popularRequests++;
    return const [
      Video(videoId: 'popular0001', title: 'Popular today', author: 'A')
    ];
  }
}
