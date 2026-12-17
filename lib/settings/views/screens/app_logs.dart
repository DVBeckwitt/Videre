import 'package:clipious/player/models/music_playback_trace.dart';
import 'package:clipious/utils/motion.dart';
import 'package:clipious/videos/models/db/progress.dart';
import 'package:auto_route/annotations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/settings/states/app_logs.dart';

import '../../models/db/app_logs.dart';

@RoutePage()
class AppLogsScreen extends StatelessWidget {
  const AppLogsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    var locals = AppLocalizations.of(context)!;
    ColorScheme colors = Theme.of(context).colorScheme;
    var textTheme = Theme.of(context).textTheme;

    return BlocProvider(
      create: (context) => AppLogsCubit(AppLogsState.init()),
      child: BlocBuilder<AppLogsCubit, AppLogsState>(
        builder: (context, state) {
          var cubit = context.read<AppLogsCubit>();
          return Scaffold(
            appBar: AppBar(
              title: Text(locals.appLogs),
              actions: [
                IconButton(
                  tooltip: locals.musicStartupMeasurements,
                  onPressed: () => _showMusicStartupMeasurements(context),
                  icon: const Icon(Icons.speed_outlined),
                ),
                IconButton(
                    onPressed: cubit.selectAll,
                    icon: const Icon(Icons.checklist))
              ],
            ),
            body: SafeArea(
              bottom: false,
              child: Stack(
                children: [
                  AnimatedPositioned(
                    duration: AppMotion.duration(context),
                    left: 0,
                    right: 0,
                    top: 0,
                    bottom: state.selected.isNotEmpty ? 50 : 0,
                    child: ListView.separated(
                      itemCount: state.logs.length,
                      itemBuilder: (context, index) {
                        AppLog log = state.logs[index];
                        return CheckboxListTile(
                          key: ValueKey(log.uuid),
                          title: Text(
                            '${log.level} - ${log.logger} - ${log.time}',
                            style: textTheme.labelSmall
                                ?.copyWith(color: colors.secondary),
                          ),
                          subtitle: Text(
                              '${log.message}${log.stacktrace != null ? '\n\n${log.stacktrace}' : ''}'),
                          dense: true,
                          visualDensity: VisualDensity.compact,
                          value: state.selected.contains(log.uuid),
                          onChanged: (bool? value) =>
                              cubit.selectLog(log.uuid, value),
                        );
                      },
                      separatorBuilder: (BuildContext context, int index) {
                        return const Divider();
                      },
                    ),
                  ),
                  AnimatedPositioned(
                      left: 0,
                      right: 0,
                      bottom: state.selected.isNotEmpty ? 0 : -50,
                      duration: AppMotion.duration(context),
                      child: InkWell(
                        onTap: cubit.copySelectedLogsToClipboard,
                        child: Container(
                          alignment: Alignment.center,
                          height: 50,
                          color: colors.secondaryContainer,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const Padding(
                                padding: EdgeInsets.only(right: 8.0),
                                child: Icon(
                                  Icons.copy,
                                  size: 15,
                                ),
                              ),
                              Text(
                                  '${locals.copyToClipBoard} (${state.selected.length})'),
                            ],
                          ),
                        ),
                      ))
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

Future<void> _showMusicStartupMeasurements(BuildContext context) =>
    showDialog<void>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, setState) {
        final locals = AppLocalizations.of(context)!;
        return ValueListenableBuilder<int>(
          valueListenable: playbackHistoryRevision,
          builder: (context, _, __) {
            final available = MusicStartupMeasurements.available;
            final summary = MusicStartupMeasurements.summary;
            return AlertDialog(
              title: Text(locals.musicStartupMeasurements),
              scrollable: true,
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(available
                      ? locals.musicStartupMeasurementsHelp
                      : locals.musicStartupMeasurementsPaused),
                  if (summary != null) ...[
                    const Divider(),
                    ..._measurementRows(context, locals, summary)
                        .map((line) => Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: line,
                            )),
                    const _MusicCooldownSnapshot(),
                  ],
                ],
              ),
              actions: [
                if (available)
                  TextButton(
                    onPressed: () => setState(() {
                      if (summary == null) {
                        MusicStartupMeasurements.start();
                      } else {
                        MusicStartupMeasurements.stop();
                      }
                    }),
                    child: Text(summary == null
                        ? locals.musicStartupMeasurementsStart
                        : locals.musicStartupMeasurementsStop),
                  ),
                TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(locals.ok)),
              ],
            );
          },
        );
      }),
    );

Widget _measurementHeading(BuildContext context, String label) => Semantics(
    header: true,
    child: Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(label, style: Theme.of(context).textTheme.titleMedium)));

Iterable<Widget> _measurementRows(BuildContext context, AppLocalizations locals,
    MusicStartupSummary summary) sync* {
  Widget latency(String label, MusicStartupLatency stats) =>
      Text(locals.musicStartupMeasurementsLatency(
        label,
        stats.count,
        stats.averageMs?.toString() ?? '—',
        stats.medianMs?.toString() ?? '—',
        stats.p95Ms?.toString() ?? '—',
      ));

  yield _measurementHeading(context, locals.musicStartupMeasurementsRecent);
  yield Text(locals.musicStartupMeasurementsOutcomes(summary.completed,
      summary.failed, summary.abandoned, summary.endedWithoutProgress));
  yield latency(locals.musicStartupMeasurementsReady, summary.ready);
  yield latency(locals.musicStartupMeasurementsProgress, summary.progress);
  for (final entry in summary.byDecoder.entries) {
    if (entry.value.count == 0) continue;
    final label = switch (entry.key) {
      MusicStartupDecoder.standby => locals.musicStartupMeasurementsStandby,
      MusicStartupDecoder.prewarmed => locals.musicStartupMeasurementsPrewarmed,
      MusicStartupDecoder.fresh => locals.musicStartupMeasurementsFresh,
      MusicStartupDecoder.unknown => locals.musicStartupMeasurementsUnknown,
    };
    yield latency(label, entry.value);
  }

  yield _measurementHeading(context, locals.musicStartupRescues);
  if (summary.recoveredBy.isEmpty) {
    yield Text(locals.musicStartupNoRescues);
  } else {
    yield Text(locals.musicStartupRescuesHelp);
    for (final entry in summary.recoveredBy.entries) {
      yield latency(_instanceName(locals, entry.key), entry.value);
    }
  }
  if (summary.failures.isNotEmpty) {
    yield _measurementHeading(context, locals.musicStartupFailureReasons);
    final reasons = summary.failures.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    for (final entry in reasons) {
      yield Text(locals.musicStartupReasonCount(
          _faultName(locals, entry.key), entry.value));
    }
  }
  yield Text(locals.musicStartupCooldownCount(summary.encounteredCooldown));
  yield _measurementHeading(context, locals.musicStartupMeasurementsPreloads);
  final preloads = summary.preloads;
  yield Text(locals.musicStartupMeasurementsPreloadCounts(
    preloads.started,
    preloads.readyUsed,
    preloads.joined,
    preloads.joinedUsed,
    preloads.unused,
    preloads.pending,
  ));
}

String _instanceName(AppLocalizations locals, MusicStartupInstance instance) =>
    switch (instance.provider) {
      MusicStartupProvider.dvBeckwitt => 'DVBeckwitt',
      MusicStartupProvider.chocolateMooUS => 'ChocolateMoo US',
      MusicStartupProvider.chocolateMooEU => 'ChocolateMoo EU',
      MusicStartupProvider.nerdVpn => 'NerdVPN',
      MusicStartupProvider.nadeko => 'Nadeko',
      MusicStartupProvider.custom => switch (instance.position) {
          null => locals.musicStartupOtherBackup,
          0 => locals.instancesFirstChoice,
          final number => locals.musicStartupBackupNumber(number),
        },
    };

String _faultName(AppLocalizations locals, MusicPlaybackFault fault) =>
    switch (fault) {
      MusicPlaybackFault.missingRecording => locals.musicStartupMissing,
      MusicPlaybackFault.unknownNotFound => locals.musicStartupNotFound,
      MusicPlaybackFault.access => locals.musicStartupAccess,
      MusicPlaybackFault.cooldown => locals.musicStartupCooldown,
      MusicPlaybackFault.unavailableRoute => locals.musicStartupRoute,
      MusicPlaybackFault.invalidMetadata => locals.musicStartupInvalidDetails,
      MusicPlaybackFault.noRendition => locals.musicStartupNoAudio,
      MusicPlaybackFault.blockedOrigin => locals.musicStartupBlocked,
      MusicPlaybackFault.openTimeout => locals.musicStartupOpenTimeout,
      MusicPlaybackFault.noProgress => locals.musicStartupNoProgress,
      MusicPlaybackFault.budgetExhausted => locals.musicStartupBudget,
      MusicPlaybackFault.chooseVersion => locals.musicStartupVersion,
      MusicPlaybackFault.decoder => locals.musicStartupPlayer,
      MusicPlaybackFault.unknown => locals.musicStartupOther,
    };

class _MusicCooldownSnapshot extends StatefulWidget {
  const _MusicCooldownSnapshot();

  @override
  State<_MusicCooldownSnapshot> createState() => _MusicCooldownSnapshotState();
}

class _MusicCooldownSnapshotState extends State<_MusicCooldownSnapshot> {
  var _snapshot = MusicStartupMeasurements.cooldowns();

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(children: [
          Expanded(
              child: _measurementHeading(
                  context, locals.musicStartupCooldownSnapshot)),
          IconButton(
            tooltip: locals.refresh,
            icon: const Icon(Icons.refresh),
            onPressed: () => setState(() {
              _snapshot = MusicStartupMeasurements.cooldowns();
            }),
          ),
        ]),
        FutureBuilder<List<MusicStartupCooldown>?>(
          future: _snapshot,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const SizedBox.shrink();
            }
            final holds = snapshot.data;
            if (holds == null) return Text(locals.musicStartupCooldownUnknown);
            if (holds.isEmpty) return Text(locals.musicStartupNoCooldown);
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final hold in holds)
                  Text(locals.musicStartupCooldownRemaining(
                      _instanceName(locals, hold.instance), hold.seconds)),
              ],
            );
          },
        ),
      ],
    );
  }
}
