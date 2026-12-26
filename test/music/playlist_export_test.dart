import 'dart:convert';

import 'package:clipious/music/services/playlist_export.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
      'Spotify local recordings retain duration and distinct opaque identities',
      () {
    const uri = 'spotify:local:A:B:Echo:188';
    Map<String, Object?> local(Object? duration, Object? identity) => {
          'localTrack': {
            'trackName': 'Echo',
            'artistName': 'A',
            'albumName': 'B',
            'trackUri': identity,
            'duration_ms': duration
          }
        };
    final rows = PlaylistExport.parse(jsonEncode({
      'playlists': [
        {
          'items': [
            local(188400, uri),
            local('188400', 'spotify:local:A:B:Echo:189'),
            local(188400, uri),
            local('not milliseconds', 12),
            {
              'track': {'trackName': 'Catalog', 'artistName': 'Official'},
              'localTrack': {
                'trackName': 'Other',
                'trackUri': uri,
                'durationMs': 42
              }
            },
          ]
        }
      ]
    })).single.tracks;
    expect(rows.map((row) => row.durationSeconds), [188, 188, 188, null, null]);
    expect(rows.first.sourceId, isNotNull);
    expect(rows.first.sourceId, isNot(contains(uri)));
    expect(rows[0], isNot(rows[1]));
    expect(rows[0], rows[2]);
    expect(rows[3].sourceId, isNull);
    expect(rows.last.title, 'Catalog');
    expect(rows.last.sourceId, isNull);
  });

  test('Apple explicit podcast marker leaves its occurrence unsearchable', () {
    String track(int id, String flag) =>
        '<key>$id</key><dict><key>Name</key><string>Echo</string>'
        '<key>Artist</key><string>A</string>$flag</dict>';
    final items = [1, 2, 3, 1, 4]
        .map((id) => '<dict><key>Track ID</key><integer>$id</integer></dict>')
        .join();
    final rows = PlaylistExport.parse('''
      <plist><dict><key>Tracks</key><dict>
        ${track(1, '<key>Podcast</key><true/>')}
        ${track(2, '<key>Podcast</key><false/>')}
        ${track(3, '<key>Podcast</key><string>true</string>')}
        ${track(4, '')}
      </dict><key>Playlists</key><array><dict>
        <key>Playlist Items</key><array>$items</array>
      </dict></array></dict></plist>
    ''').single.tracks;
    expect(rows.map((row) => row.artist), [null, 'A', 'A', null, 'A']);
    expect(rows.map((row) => row.sourceId), ['1', '2', '3', '1', '4']);
  });
}
