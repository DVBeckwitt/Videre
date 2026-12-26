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
const youtubeMusicPublisher = 'UC-9-kyTW8ZkZNDHQJ6FgpwQ';

// Search terms are market-local requests to the selected instance. An alias
// only identifies a style after the publisher and playlist ID are verified.
const musicGenreEditorialAliases = <String, List<String>>{
  'lo-fi': ['lofi', 'lo fi'],
  'afrobeats': ['afro beats', 'afro-beats'],
  'hip-hop/rap': ['hip hop', 'hip-hop', 'rap'],
  'r&b/soul': ['r&b', 'rnb', 'rhythm and blues'],
};

const musicGenreEditorialQueries = <String, List<String>>{
  'house': ['house hits'],
  'lo-fi': ['lofi beats'],
  'afrobeats': ['afropop', 'afro beats'],
  'ambient': ['ambient essentials', 'ambient soundscapes'],
};

// The audited mix detail can omit the publisher. Pin the observed title as
// well as the ID in that case.
const usMusicGenreEditorialTitles = {
  'house': 'Huge House Anthems',
  'lo-fi': 'Lofi Loft',
  'salsa': 'Classic Salsa Hits',
  'bluegrass': 'Essential Bluegrass',
};

const usMusicGenrePlaylists = {
  'ambient': (
    id: 'PLNYc1--mkywgpYGAbjz9lELqoThHpx12a',
    publisher: 'UCCiy_iUaAjvgt0wOLQMJZ6w'
  ), // The Ambient Zone
  'afrobeats': (
    id: 'PL9tY0BWXOZFufJOabZGuV93QVdZzouWyc',
    publisher: 'UC2pmfLm7iq6Ov1UwYrWYkZA'
  ), // Vevo

  'house': (
    id: 'RDCLAK5uy_nBrLYLD4uLur0yOG-Ayla-Ig64ZzZcy7A',
    publisher: youtubeMusicPublisher
  ),
  'lo-fi': (
    id: 'RDCLAK5uy_kb7EBi6y3GrtJri4_ZH56Ms786DFEimbM',
    publisher: youtubeMusicPublisher
  ),
  'salsa': (
    id: 'RDCLAK5uy_lRQbFalJOe45Qa-ERq9tTVUIv6WZFW_WA',
    publisher: youtubeMusicPublisher
  ),
  'bluegrass': (
    id: 'RDCLAK5uy_lGQ-0FFaPuWq8QI-KDIg8SaADWGUEPTjo',
    publisher: youtubeMusicPublisher
  ),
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
