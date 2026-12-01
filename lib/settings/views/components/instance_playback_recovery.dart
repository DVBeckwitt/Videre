import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../app/states/app.dart';
import '../../../globals.dart' show db;
import '../../../l10n/generated/app_localizations.dart';
import '../../../player/models/playback_instance_fallback.dart';
import '../../../player/models/playback_reliability.dart';
import '../../../utils.dart' show selectKeys;
import '../../../utils/interfaces/db.dart';
import '../../../utils/motion.dart';
import '../../../utils/views/tv/components/tv_overscan.dart';
import '../../models/db/person_profile.dart';
import '../../models/db/server.dart';
import '../../models/instance_activity_preferences.dart';
import 'saved_account_setting.dart';

final _select = <ShortcutActivator, Intent>{
  for (final key in selectKeys) SingleActivator(key): const ActivateIntent(),
};

Future<void> showInstancePlaybackRecovery(BuildContext context,
        {required bool television}) =>
    Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (_) =>
            InstancePlaybackRecoveryScreen(television: television)));

class InstancePlaybackRecoveryScreen extends StatefulWidget {
  final bool television;

  const InstancePlaybackRecoveryScreen({super.key, required this.television});

  @override
  State<InstancePlaybackRecoveryScreen> createState() =>
      _InstancePlaybackRecoveryScreenState();
}

class _InstancePlaybackRecoveryScreenState
    extends State<InstancePlaybackRecoveryScreen> {
  late final _app = context.read<AppCubit>();
  late final _sessionRevision = _app.state.sessionRevision;
  final _database = db;
  late final _owner = _database.forProfile(_database.profileId);
  bool _saving = false;

  bool get _current =>
      identical(db, _database) &&
      db.profileId == _owner.profileId &&
      !_app.isClosed &&
      _app.state.sessionRevision == _sessionRevision &&
      !_app.state.globalLoading &&
      !_app.state.sessionRecoveryRequired;

  Future<void> _save(Future<void> Function() save) async {
    if (!_current || _saving) return;
    setState(() => _saving = true);
    try {
      await save();
    } catch (_) {
      if (mounted && _current) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(AppLocalizations.of(context)!.itemlistErrorGeneric)));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _chooseRetries(int current) async {
    final locals = AppLocalizations.of(context)!;
    final count = await showDialog<int>(
      context: context,
      animationStyle: AppMotion.dialogStyle(context),
      builder: (context) => Shortcuts(
        shortcuts: _select,
        child: SimpleDialog(
          title: Text(locals.playbackBackendRetries),
          children: [
            for (var count = 0;
                count <= PlaybackInstanceFallback.maxBackendRetries;
                count++)
              ListTile(
                autofocus: count == current,
                selected: count == current,
                title: Text('$count'),
                onTap: () => Navigator.of(context).pop(count),
              ),
          ],
        ),
      ),
    );
    if (!mounted || count == null || count == current) return;
    await _save(
        () => PlaybackInstanceFallback.saveBackendRetries(_owner, count));
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    context.watch<AppCubit>();
    final current = _current;
    final body = ValueListenableBuilder<int>(
      valueListenable: PlaybackInstanceFallback.revision,
      builder: (context, _, __) {
        final canEdit = current && !_saving;
        final count = current
            ? PlaybackInstanceFallback.backendRetries(_owner)
            : PlaybackInstanceFallback.defaultBackendRetries;
        return ListView(
          children: [
            ListTile(
              key: const ValueKey('playback-backend-retries-setting'),
              autofocus: widget.television,
              leading: const Icon(Icons.replay),
              title: Text(locals.playbackBackendRetries),
              subtitle: Text(locals.playbackBackendRetriesHelp),
              trailing: Text('$count'),
              onTap: canEdit ? () => _chooseRetries(count) : null,
            ),
            ListTile(
              key: const ValueKey('playback-reliability-setting'),
              leading: const Icon(Icons.bar_chart),
              title: Text(locals.playbackReliability),
              onTap: current
                  ? () => showDialog<void>(
                      context: context,
                      animationStyle: AppMotion.dialogStyle(context),
                      builder: (_) => _PlaybackReliabilityDialog(
                          owner: _owner, isCurrent: () => _current))
                  : null,
            ),
            SwitchListTile(
              key: const ValueKey('playback-backup-sharing-setting'),
              secondary: const Icon(Icons.people_outline),
              title: Text(locals.playbackBackupSharing),
              subtitle: Text(locals.playbackBackupSharingHelp),
              value: current && PlaybackInstanceFallback.sharingEnabled(_owner),
              onChanged: canEdit
                  ? (enabled) => _save(() =>
                      PlaybackInstanceFallback.saveSharing(_owner, enabled))
                  : null,
            ),
          ],
        );
      },
    );
    return Scaffold(
      appBar: AppBar(title: Text(locals.instancesPlaybackRecovery)),
      body: SafeArea(
        child: Shortcuts(
          shortcuts: _select,
          child: widget.television ? TvOverscan(child: body) : body,
        ),
      ),
    );
  }
}

class _PlaybackReliabilityDialog extends StatefulWidget {
  final IDbClient owner;
  final bool Function() isCurrent;

  const _PlaybackReliabilityDialog(
      {required this.owner, required this.isCurrent});

  @override
  State<_PlaybackReliabilityDialog> createState() =>
      _PlaybackReliabilityDialogState();
}

class _PlaybackReliabilityDialogState
    extends State<_PlaybackReliabilityDialog> {
  final _scroll = ScrollController();
  late final _updates = Listenable.merge(
      [PlaybackInstanceFallback.revision, PlaybackReliability.revision]);
  late final _accounts = _readAccounts();

  Future<(List<Server>, List<PersonProfile>)> _readAccounts() async {
    final owner = widget.owner;
    final local = (await owner.getServers())
        .where((account) => account.profileId == owner.profileId)
        .toList();
    final current = local.where((account) => account.inUse).firstOrNull;
    final primaries = {
      for (final activity in [InstanceActivity.video, InstanceActivity.music])
        if (InstanceActivityPreferences.resolvePrimary(owner, activity, current)
            case final primary?)
          primary,
    };
    final backupGroups = await Future.wait([
      for (final primary in primaries)
        PlaybackInstanceFallback.choicesFor(owner, primary, local,
            allowShared: true),
    ]);
    final profiles = await owner.getProfiles();
    final shared = {
      for (final backup in backupGroups.expand((accounts) => accounts))
        if (backup.profileId != owner.profileId)
          (backup.profileId, backup.accountId): backup,
    };
    return (
      [
        ...local,
        ...shared.values,
      ],
      profiles
    );
  }

  bool _available(Server account) {
    final owner = widget.owner;
    if (account.profileId == owner.profileId) return true;
    try {
      final source = owner.forProfile(account.profileId);
      return source.profileId == account.profileId &&
          PlaybackInstanceFallback.sharingEnabled(source) &&
          source.getAccount(account.accountId) != null;
    } on StateError {
      return false;
    } on UnsupportedError {
      return false;
    }
  }

  void _scrollPage(int direction) {
    if (!_scroll.hasClients || !_scroll.position.hasContentDimensions) return;
    final position = _scroll.position;
    final offset = position.pixels + direction * position.viewportDimension / 2;
    position.jumpTo(offset
        .clamp(position.minScrollExtent, position.maxScrollExtent)
        .toDouble());
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    context.watch<AppCubit>();
    final owner = widget.owner;
    String outcome(PlaybackReliabilityCount counts) => counts.attempts == 0
        ? locals.playbackReliabilityEmpty
        : locals.playbackReliabilityCounts(counts.successes, counts.failures);
    String accountLabel(Server account, List<PersonProfile> profiles) {
      final label = savedAccountLabel(account, locals);
      if (account.profileId == owner.profileId) return label;
      final profile = profiles
          .where((person) => person.id == account.profileId)
          .firstOrNull;
      return locals.playbackBackupSharedChoice(
          profile?.name ?? locals.profiles, label);
    }

    return Shortcuts(
      shortcuts: _select,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
              _scrollPage(-1),
          const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
              _scrollPage(1),
        },
        child: AlertDialog(
          title: Text(locals.playbackReliability),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              controller: _scroll,
              child: FutureBuilder(
                future: _accounts,
                builder: (context, snapshot) {
                  if (!widget.isCurrent()) return const SizedBox.shrink();
                  if (snapshot.hasError) {
                    return Text(locals.itemlistErrorGeneric);
                  }
                  final data = snapshot.data;
                  if (data == null) {
                    return const MotionLoadingIndicator(
                        child: LinearProgressIndicator());
                  }
                  final (accounts, profiles) = data;
                  return ListenableBuilder(
                    listenable: _updates,
                    builder: (context, _) {
                      if (!widget.isCurrent()) return const SizedBox.shrink();
                      final available = accounts.where(_available).toList();
                      return Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (available.isEmpty)
                            Text(locals.playbackReliabilityEmpty),
                          for (final account in available) ...[
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(accountLabel(account, profiles)),
                              subtitle: Text(outcome(
                                  PlaybackReliability.account(owner, account))),
                            ),
                            for (final (index, backend)
                                in (account.backendSelector?.options ?? [])
                                    .indexed)
                              ListTile(
                                contentPadding:
                                    const EdgeInsetsDirectional.only(start: 16),
                                dense: true,
                                title: Text(backend.label),
                                subtitle: Text(outcome(
                                    PlaybackReliability.backend(
                                        owner, account, index))),
                              ),
                          ],
                        ],
                      );
                    },
                  );
                },
              ),
            ),
          ),
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () => Navigator.of(context).pop(),
              child: Text(MaterialLocalizations.of(context).closeButtonLabel),
            ),
          ],
        ),
      ),
    );
  }
}
