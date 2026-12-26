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
  'pop': "Today's Pop",
  'house': 'Huge House Anthems',
  'lo-fi': 'Lofi Loft',
  'salsa': 'Classic Salsa Hits',
  'opera': 'Opera for the Ages',
  // The search listing still says "Party in the Trap". Require the current
  // detail title for this exact playlist when the publisher field is empty.
  'trap': 'Trap Anthems',
  'bluegrass': 'Essential Bluegrass',
};

// Only identifiers are stored. Read titles and members through the selected
// Music instance and require the matching channel and style on every page.
const usMusicGenrePlaylists = {
  'african': (
    id: 'PLg48S-qywklsWUghMABHirfcdKKlrnzD-',
    publisher: 'UCQY5ecTytxy0cNPfUg1mXZw'
  ), // 21Charts
  'alternative': (
    id: 'PLmXxqSJJq-yWTswOPWtZVTrs5ZAAjFB_j',
    publisher: 'UCWEtnEiVwUy7mwFeshyAWLA'
  ), // RHINO
  'amapiano': (
    id: 'PLaaVen57lEb-fUSkehlUB756VCzre6t4U',
    publisher: 'UCCkDyqA0TSnoCozfachtPew'
  ), // by NUEWAV
  'arabic': (
    id: 'PLP3N4VElQl5Hi8n3JpU7ptAifmUBCNoLf',
    publisher: 'UCaZjjCWCpdYBddAvbZw3zvQ'
  ), // Redlist - Current Sounds
  'baile funk': (
    id: 'PL-Ib2GEAKYzfDpJTJQJZ2jFYl-gUuI5rt',
    publisher: 'UCGA8wTDYmKqtR_dlsBlGruw'
  ), // JFB Records
  'bollywood': (
    id: 'PLHuHXHyLu7BFXwVPMD-AgQ7bFeMiExPGr',
    publisher: 'UC56gTxNs4f9xZ7Pa2i5xNzg'
  ), // Sony Music India
  'bossa nova': (
    id: 'PLxBu9ej9T-WeXrSl7pt62FOacP6tvn03-',
    publisher: 'UCXwbBa42hVglH5k58Cz_nvw'
  ), // Dave Holmes
  'c-pop': (
    id: 'PLuGv3J3J3S-CRdpZiawveja3S8Cd7KOME',
    publisher: 'UCzCCA50ytyScmryOFcm8vpw'
  ), // Dreamy Eye 夢眼 Channel
  'caribbean': (
    id: 'PL-AbvS0qH-yQ_Ul4bFaFj2DAr6TAz1X_K',
    publisher: 'UCOxwy58jz9SU2VaKM0y6dlg'
  ), // Royal Pineapple
  'celtic': (
    id: 'PL01430065947B667E',
    publisher: 'UCSeJA6az0GrNM4_-pl3HQSQ'
  ), // Adrian von Ziegler
  'children’s music': (
    id: 'PL028565C616627F50',
    publisher: 'UCLsooMJoIpl_7ux2jvdPB-Q'
  ), // Super Simple Songs - Kids Songs
  'christian': (
    id: 'PL9tY0BWXOZFtd7mNMOEmGko-JRdkdWV-s',
    publisher: 'UC2pmfLm7iq6Ov1UwYrWYkZA'
  ), // Vevo
  'dance': (
    id: 'PLeDakahyfrO84mbaSqsAPpBtzWlq4mPFg',
    publisher: 'UCGJdzJQ3R1BpahSvcFq23HA'
  ), // TOPSIFY
  'dancehall': (
    id: 'PL34N1lqctuKoy0Hri8VU8q2AF6hoJl9up',
    publisher: 'UC0IhfCyCXClXKRMK1rxLbPA'
  ), // Damion Moore
  'disco': (
    id: 'PLGBuKfnErZlAGTaM4VCcpOPCUjpQu0HmW',
    publisher: 'UCwtKO1Vwz-7g0nBxBQcU4bg'
  ), // Redlist Decades
  'drum and bass': (
    id: 'PLAEfXHuNOsEYZWOt1if5q0GHmMoc1ICIk',
    publisher: 'UCr8oc-LOaApCXWLjL7vdsgw'
  ), // UKF Drum & Bass
  'dubstep': (
    id: 'PL71B8152559FA2805',
    publisher: 'UCfLFTP1uTuIizynWsZq2nkQ'
  ), // UKF Dubstep
  'edm': (
    id: 'PLm90DCMQmtllXOq2mgCM8gVtil4ixm_Zc',
    publisher: 'UCBOR_FNrIuKxdA2nLgA7iBA'
  ), // Best playlists by Jim Music For You
  'electronic': (
    id: 'PLRBp0Fe2GpgnZOm5rCopMAOYhZCPoUyO5',
    publisher: 'UC_aEa8K-EOJ3D6gOs7HcyNg'
  ), // NoCopyrightSounds
  'flamenco': (
    id: 'PLXl9q53Jut6lvlHNY7RpP3L8j2UPTsdeI',
    publisher: 'UC9izrXKpP0m5p_zrFbhx8-A'
  ), // Top Playlists
  'folk': (
    id: 'PL9tY0BWXOZFuw0SqN_0Fql-wlXy8qD-uv',
    publisher: 'UC2pmfLm7iq6Ov1UwYrWYkZA'
  ), // Vevo
  'forró': (
    id: 'PLz5qkjG8i6lP0xvJNUF_F1NGcNjmyEQ6Z',
    publisher: 'UCT7iJo8WSncBMZOavHMT-MA'
  ), // Minhas Listas De Músicas
  'funk': (
    id: 'PLBA986EF6C0FAA1D9',
    publisher: 'UCWen6N7p_a31dLGUhF4zltQ'
  ), // Jürgen Ungemach (maxx-bass)
  'gospel': (
    id: 'PLmGouTBbived7Cy0F795kR2c_GEfa-Z-T',
    publisher: 'UCCIvdYzzflyBqYKkmpcPjvw'
  ), // New Top Songs
  'grunge': (
    id: 'PLHSSYoWSf0_xbMkplNlQU87bbm9QL_B6L',
    publisher: 'UCvkpga3AGbTfvFFWS52F2vA'
  ), // Nika Božić
  'holiday': (
    id: 'PLs_BtJUr-PzQQLWIg82WdIOyYs0An9jzi',
    publisher: 'UC4sYm9wRMr4uUVln4DywKOg'
  ), // Filtr
  'indian classical': (
    id: 'PLUF0f6tPgIwioduOohRYrN9qgYk3Aij6h',
    publisher: 'UCWEJt0-LJuRE0seaIMIm2jA'
  ), // darbarfestival
  'indie': (
    id: 'PLOhV0FrFphUfHqxfhIBju7zu_2CTqG01F',
    publisher: 'UChF8eHJdOh8daKffa5v47yg'
  ), // Music & Trends
  'instrumental': (
    id: 'PLm90DCMQmtlmlR8lW9bZN9XSfV17pwMGb',
    publisher: 'UCBOR_FNrIuKxdA2nLgA7iBA'
  ), // Best playlists by Jim Music For You
  'j-pop': (
    id: 'PLaodxkj-4NkSJ3vCfuFytfP29lgH3Eb1S',
    publisher: 'UCCy_q-N7F2FOIZ6ZggHIAKg'
  ), // Sony Music Japan
  'k-pop': (
    id: 'PLOHoVaTp8R7ccrQM3EpCTVDdwHhXrJhXS',
    publisher: 'UCYF2mpdsDop3KhxvmsVEhrA'
  ), // #NewMusic Top Charts
  'latin pop': (
    id: 'PL9tY0BWXOZFsxLJ4OpQdK9GwvZWHqHLBH',
    publisher: 'UC2pmfLm7iq6Ov1UwYrWYkZA'
  ), // Vevo
  'musical theatre': (
    id: 'PLF-iOAqfynALGRiAzrfMCP69MWLF-zPJ1',
    publisher: 'UCz8CnJIF7iE3vEKAkJFj-OA'
  ), // Banno
  'new age': (
    id: 'PLF7Jx4wu3_vZOeDGl7ZT5NkSquOHrWi-k',
    publisher: 'UCGryUVrPX5TxyRP6TsUih8A'
  ), // Chris Collins
  'punk': (
    id: 'PLGXbBW1RbSb6S1LFTOXwzvTwDGWko1X0B',
    publisher: 'UCfrgGLjulGYKK-G3XtOZ7Jg'
  ), // Redlist - Top Sounds
  'r&b/soul': (
    id: 'PLi13rLFLL6Q8h6kbXHkXIKJJn9IX5Qtx5',
    publisher: 'UCrduWDMmDQbx1U_-VCnmEMQ'
  ), // Redlist - Favorite Music
  'reggae': (
    id: 'PLRH43FHT5_3gb3tc3NL9pOlnSQcfMGiVb',
    publisher: 'UCkOLLuoSLB69tWBaxaMUxJA'
  ), // Loularkilla
  'reggaeton': (
    id: 'PLo3pNg0eiPc8rRO3XqFnl1Je2GTu7am-F',
    publisher: 'UCGIgLRzGh8OCiuq9yBaVzYA'
  ), // Redlist - Worldwide Hits
  'samba': (
    id: 'PLrfZxX8hkxO15GSXDHJrGyalBInbETmUg',
    publisher: 'UC4RpQrKm2J9ZQ6nFEErqxlA'
  ), // pititecawine
  'sertanejo': (
    id: 'PLuEG_vV6dDVq7UmbCZ1vLsvLR0AitK8fb',
    publisher: 'UCMgURx4bipyyIWg9zFpkwGw'
  ), // TopMusicas
  'singer-songwriter': (
    id: 'PLw9LHJQG82HmbatMKjABGHDvEuhFUZJg_',
    publisher: 'UCOPs3zTSGjAnUTDgDME3N2g'
  ), // Acoustic Songwriters
  'ska': (
    id: 'PLhIZFdABHvq6ZGpirfvjOQdzoZ1mFYxG4',
    publisher: 'UCuDxC7Dm9k-s0hu1qTqzSAQ'
  ), // Kristina Kristina
  'soca': (
    id: 'PLtytcEbClKCw8Z7Jx44fANHDAAAGiEen9',
    publisher: 'UChrjz9yiHO-GlQ2QFSsNx2w'
  ), // JulianspromosTV | Soca Music
  'soundtrack': (
    id: 'PL4BrNFx1j7E5qDxSPIkeXgBqX0J7WaB2a',
    publisher: 'UCk9Vi2DSLUzDGNO2JvWWvYA'
  ), // UKBackintheDay
  'techno': (
    id: 'PLaLWNpJCbH_pJ23YMJd-0ob6bB8iQm0bS',
    publisher: 'UC99lMmo7gI_DJo-usFiMSDA'
  ), // Wavey
  'trance': (
    id: 'PLjBdICPNt9p3z-UmqYPoBAPLwi-h5b9mX',
    publisher: 'UCToHPCrIbzvxS7-88vPc8dw'
  ), // Gavin Gilchrist
  'world': (
    id: 'PLLK8JI2DIu4q7araFSxIG5dfnE5kDI8YS',
    publisher: 'UC99_jCk6E4uWRdCR1qiaLYQ'
  ), // beachsidecrew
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
  'opera': (
    id: 'RDCLAK5uy_mbHOHCYgimRm1xwaa_UARrX6CC3vaPd1M',
    publisher: youtubeMusicPublisher
  ),
  'trap': (
    id: 'RDCLAK5uy_kc4LIsE0KNO69Yql4rnUIW0xJCBp5d3MM',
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

// Some instances serve the editorial IDs above as short, overlapping
// mixes. These regular playlists offer an independent page of recordings.
const usMusicGenreFullPlaylists = {
  'bluegrass': (
    id: 'PLKfTL_Aias0ztKNYcuMuwSnWTQBEm2Rmf',
    publisher: 'UCPqUp8rtY8WQs1SAjvrkfHQ'
  ), // Matte Hanson
  'house': (
    id: 'PL548ry1aCZZNb4-hm88tQxqhP4A_5tBJY',
    publisher: 'UC-b_AV39p89uKv6e5lAI3Sw'
  ), // Heartless Productions
  'lo-fi': (
    id: 'PLOzDu-MXXLliO9fBNZOQTBDddoA3FzZUo',
    publisher: 'UC0fiLCwTmAukotCXYnqfj0A'
  ), // the bootleg boy
  'opera': (
    id: 'PLY3b2hAXn3wkW4aX6xlmJkY-htMmKyKq8',
    publisher: 'UCVaUykaWV-kceYUNcJ0PC0A'
  ), // Chau Fucao
  'pop': (
    id: 'PLLRIXAxtV8zwSNxHwvdMVsxshybCCyuRT',
    publisher: 'UC29QZcKH_z9oYyNlAeXhSxQ'
  ), // Timeless Hits
  'salsa': (
    id: 'PL4U35lg0iKyZGrx9YITNqfgBwlah7Rm8A',
    publisher: 'UCvhWvVrTNI8DiEuRI0kXJpg'
  ), // Redlist - Exitos
  'trap': (
    id: 'PLC1og_v3eb4hrv4wsqG1G5dsNZh9bIscJ',
    publisher: 'UCa10nxShhzNrCE1o2ZOPztg'
  ), // Trap Nation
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
