import 'package:flutter/material.dart';

import '../../../globals.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../network/content_link.dart';
import '../../models/music_artist.dart';
import '../../models/music_artist_identity.dart';
import '../../services/music_library_service.dart';
import '../screens/music.dart';

Future<MusicArtistCredit?> chooseMusicSongArtist(BuildContext context,
    List<MusicArtistCredit> artists, String Function(MusicArtistCredit) label) {
  return showDialog<MusicArtistCredit>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(AppLocalizations.of(context)!.musicOpenArtist),
      children: [
        for (final credit in artists)
          SimpleDialogOption(
            onPressed: () => Navigator.of(context).pop(credit),
            child: Text(label(credit)),
          ),
      ],
    ),
  );
}

class MusicSongArtists extends StatelessWidget {
  const MusicSongArtists({
    super.key,
    required this.credits,
    required this.isCurrent,
    this.aliases,
    this.style,
    this.onNavigate,
    this.interactive = true,
  });

  final List<MusicArtistCredit> credits;
  final MusicArtistAliases? aliases;
  final bool Function() isCurrent;
  final TextStyle? style;
  final VoidCallback? onNavigate;
  final bool interactive;

  @override
  Widget build(BuildContext context) {
    final artists = credits
        .where((artist) => artist.songArtistName.trim().isNotEmpty)
        .toList();
    if (artists.isEmpty) return const SizedBox.shrink();
    late final namesById = aliases ??
        MusicLibraryService.forProfile(db, db.profileId).artistAliases;
    String label(MusicArtistCredit artist) => switch (artist.id) {
          final id? =>
            namesById[MusicArtistIdentity.catalog(id)] ?? artist.songArtistName,
          null => artist.songArtistName,
        };
    final names = artists.map(label).join(', ');
    final eligible = artists
        .where((artist) =>
            artist.id != null ||
            ContentLink.completeWebAddress(artist.songArtistName.trim()) ==
                null)
        .toList();
    if (!interactive || eligible.isEmpty) {
      return Text(names,
          maxLines: 1, overflow: TextOverflow.ellipsis, style: style);
    }
    final locals = AppLocalizations.of(context)!;
    return Semantics(
      button: true,
      onTapHint: locals.musicOpenArtist,
      child: InkWell(
        borderRadius: BorderRadius.circular(4),
        onTap: () async {
          if (!isCurrent() || !TickerMode.of(context)) return;
          onNavigate?.call();
          final artist = eligible.length == 1
              ? eligible.single
              : await chooseMusicSongArtist(context, eligible, label);
          if (artist == null ||
              !context.mounted ||
              !isCurrent() ||
              !TickerMode.of(context)) {
            return;
          }
          MusicScreen.openSongArtist(context, artist);
        },
        child: Text(names,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style?.copyWith(
                decoration: TextDecoration.underline,
                decorationColor: Theme.of(context).colorScheme.outlineVariant)),
      ),
    );
  }
}
