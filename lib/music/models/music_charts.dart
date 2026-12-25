enum MusicChartType { songs, musicVideos }

typedef MusicChart = ({
  String? countryCode,
  String playlistId,
  MusicChartType type,
});

// The publisher also maintains US Top 50 Music Videos by genre. The
// combined charts cover Dance & Electronic, Hard Rock & Metal and Country
// & Americana. Never infer the publisher from a playlist's title.
const musicChartPublisher = 'UCrKZcyOJVWnJ60zM1XWllNw';
const usMusicGenreCharts = {
  'rock': 'PL4fGSI1pDJn5LOptOQixqnzXNGjNXAgYY',
  'pop': 'PL4fGSI1pDJn77aK7sAW2AT0oOzo5inWY8',
  'metal': 'PL4fGSI1pDJn4w4wTTgOmP_S80PoCtbGrL',
  'hard rock': 'PL4fGSI1pDJn4w4wTTgOmP_S80PoCtbGrL',
  'latin': 'PL4fGSI1pDJn5O8siDeZuI_4hbk6JWtTX1',
  'jazz': 'PL4fGSI1pDJn7Wkr6Ll6ds1AhA42rT8uaU',
  'hip-hop/rap': 'PL4fGSI1pDJn4fmCoF1vKHLtivI0f9yHiF',
  'dance': 'PL4fGSI1pDJn4rBU0RHnR6-b1_uE20CzRH',
  'electronic': 'PL4fGSI1pDJn4rBU0RHnR6-b1_uE20CzRH',
  'country': 'PL4fGSI1pDJn4EBsWVeFpcSAVOFMfhyipg',
};

// Public playlists for Explore only. A fixed playlist avoids mix endpoints
// that repeat the last video instead of continuing the collection.
const usMusicGenrePlaylists = {
  'pop': (
    id: 'RDCLAK5uy_mvPJO7smbmUuPjfFs5gEW0e0sIAJ1ngDo',
    publisher: 'UC-9-kyTW8ZkZNDHQJ6FgpwQ'
  ), // YouTube Music
  'classical': (
    id: 'PLcSkPXginhQfHUDRAQDukt8fnmbp5JdiH',
    publisher: 'UC34DbNyD_0t8tnOc5V38Big'
  ), // Deutsche Grammophon
  'blues': (
    id: 'PLjzeyhEA84sQKuXp-rpM1dFuL2aQM_a3S',
    publisher: 'UCFQ7UIzqJtDMYU3r54PAyyg'
  ), // Redlist - Universal Music
};

// Public playlists from YouTube Music Global Charts (UCrKZcyOJVWnJ60zM1XWllNw).
// Only the IDs are bundled. The selected Invidious instance supplies each
// playlist's current tracks using its ordinary public playlist route.
const musicCharts = <MusicChart>[
  (
    countryCode: null,
    playlistId: 'PL4fGSI1pDJn6puJdseH2Rt9sMvt9E2M4i',
    type: MusicChartType.songs,
  ),
  (
    countryCode: null,
    playlistId: 'PL4fGSI1pDJn5kI81J1fYWK5eZRl1zJ5kM',
    type: MusicChartType.musicVideos,
  ),
  (
    countryCode: 'BR',
    playlistId: 'PL4fGSI1pDJn4Gs2meaJRo9O8PNYvhjHIg',
    type: MusicChartType.musicVideos,
  ),
  (
    countryCode: 'IN',
    playlistId: 'PL4fGSI1pDJn40WjZ6utkIuj2rNg-7iGsq',
    type: MusicChartType.musicVideos,
  ),
  (
    countryCode: 'JP',
    playlistId: 'PL4fGSI1pDJn4-UIb6RKHdxam-oAUULIGB',
    type: MusicChartType.songs,
  ),
  (
    countryCode: 'JP',
    playlistId: 'PL4fGSI1pDJn5FhDrWnRp2NLzJCoPliNgT',
    type: MusicChartType.musicVideos,
  ),
  (
    countryCode: 'MX',
    playlistId: 'PL4fGSI1pDJn5cDciLg1q9tabl7gzBZWOp',
    type: MusicChartType.musicVideos,
  ),
  (
    countryCode: 'KR',
    playlistId: 'PL4fGSI1pDJn6jXS_Tv_N9B8Z0HTRVJE0m',
    type: MusicChartType.songs,
  ),
  (
    countryCode: 'SG',
    playlistId: 'PL4fGSI1pDJn6NXctD9ORkRNLT7DwyhIOw',
    type: MusicChartType.musicVideos,
  ),
  (
    countryCode: 'TR',
    playlistId: 'PL4fGSI1pDJn6rnJKpaAkK1XK8QUfa9KqP',
    type: MusicChartType.musicVideos,
  ),
  (
    countryCode: 'US',
    playlistId: 'PL4fGSI1pDJn69On1f-8NAvX_CYlx7QyZc',
    type: MusicChartType.musicVideos,
  ),
];
