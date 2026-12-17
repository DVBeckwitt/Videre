import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../app/states/app.dart';
import '../../../globals.dart' show db;
import '../../../l10n/generated/app_localizations.dart';
import '../../../player/views/components/player_modal_back_handler.dart';
import '../../../utils.dart' show selectKeys;
import '../../../utils/motion.dart';
import '../../../utils/views/tv/components/tv_overscan.dart';
import '../../models/db/person_profile.dart';
import '../../models/db/server.dart';
import '../../models/db/settings.dart';
import '../../models/instance_activity_preferences.dart';
import '../../states/add_server.dart';
import '../components/instance_playback_recovery.dart';
import '../components/saved_account_setting.dart' show savedAccountLabel;
import '../components/saved_instance_navigation.dart';
import '../components/test_all_backups.dart';
import '../components/unsaved_settings_guard.dart';

final _remoteSelect = <ShortcutActivator, Intent>{
  for (final key in selectKeys) SingleActivator(key): const ActivateIntent(),
};

Future<void> openInstancesSettings(BuildContext context,
        {required bool television, InstanceActivity? activity}) =>
    Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) =>
          InstancesScreen(television: television, activity: activity),
    ));

class InstancesScreen extends StatelessWidget {
  const InstancesScreen({
    super.key,
    required this.television,
    this.activity,
    this.recovery = false,
  }) : assert(!recovery || activity == null);

  final bool television;
  final InstanceActivity? activity;
  final bool recovery;

  @override
  Widget build(BuildContext context) => recovery
      ? InstancePlaybackRecoveryScreen(television: television)
      : _InstancesPage(television: television, activity: activity);
}

class _InstancesPage extends StatefulWidget {
  const _InstancesPage({required this.television, required this.activity});

  final bool television;
  final InstanceActivity? activity;

  @override
  State<_InstancesPage> createState() => _InstancesPageState();
}

typedef _Accounts = ({
  List<Server> owned,
  Server? current,
  Map<String, String> profileNames,
});
typedef _Option<T> = ({T value, String label});

enum _BackupAction { replace, up, down, remove }

class _InstancesPageState extends State<_InstancesPage> {
  late final _database = db;
  late final _owner = _database.forProfile(_database.profileId);
  late var _accounts = _readAccounts();
  late final _initial =
      InstanceActivityPreferences.preference(_owner, widget.activity!);
  late var _primary = _initial.primaryChoice;
  late final _backups = _initial.backups.toList();
  bool _saving = false;
  bool _openingChoice = false;
  String? _announcement;

  bool get _current =>
      mounted &&
      identical(db, _database) &&
      _database.profileId == _owner.profileId;

  bool get _changed =>
      widget.activity != null &&
      (_primary != _initial.primaryChoice ||
          !listEquals(_initial.backups, _backups));

  AppLocalizations get _locals => AppLocalizations.of(context)!;

  @override
  void initState() {
    super.initState();
    InstanceActivityPreferences.revision.addListener(_refresh);
  }

  @override
  void dispose() {
    InstanceActivityPreferences.revision.removeListener(_refresh);
    super.dispose();
  }

  Future<_Accounts> _readAccounts() async {
    final profiles = await _owner.getProfiles();
    final owned = await InstanceActivityPreferences.primaryChoices(_owner);
    return (
      owned: owned,
      current: owned.where((account) => account.inUse).firstOrNull,
      profileNames: {for (final profile in profiles) profile.id: profile.name},
    );
  }

  void _refresh() {
    final updated = _readAccounts();
    setState(() {
      _accounts = updated;
    });
  }

  String _activityLabel(InstanceActivity activity) => switch (activity) {
        InstanceActivity.video => _locals.instancesVideoPlayback,
        InstanceActivity.music => _locals.music,
        InstanceActivity.downloads => _locals.downloads,
      };

  IconData _activityIcon(InstanceActivity activity) => switch (activity) {
        InstanceActivity.video => Icons.ondemand_video_outlined,
        InstanceActivity.music => Icons.music_note_outlined,
        InstanceActivity.downloads => Icons.download_outlined,
      };

  String _currentLabel(Server? account) => account == null
      ? _locals.instancesNoCurrent
      : savedAccountLabel(account, _locals);

  String _dynamicChoiceLabel(Server? current) => _locals.instancesCurrentChoice(
      _locals.instancesUseCurrent, _currentLabel(current));

  String _backupLabel(Server account, _Accounts accounts) {
    final label = savedAccountLabel(account, _locals);
    if (account.profileId == _owner.profileId) return label;
    return _locals.playbackBackupSharedChoice(
        accounts.profileNames[account.profileId] ?? _locals.profiles, label);
  }

  bool _canRank(InstanceActivity activity, _Accounts accounts, Server? first) =>
      activity != InstanceActivity.downloads &&
      first != null &&
      accounts.owned.any(
          (other) => !InstanceActivityPreferences.sameOrigin(first, other));

  Server? _resolveBackup(
          InstanceActivity activity, Server? first, String choice) =>
      first == null
          ? null
          : InstanceActivityPreferences.resolveBackupChoice(
              _owner,
              activity,
              first,
              choice,
              allowSharedPlayback: activity != InstanceActivity.downloads,
            );

  List<bool> _availableBackups(InstanceActivity activity, _Accounts accounts,
      Server? first, List<String> choices) {
    final found = <Server>[];
    return choices.map((id) {
      if (InstanceActivityPreferences.isAutomatic(id)) {
        return choices.length == 1 && _canRank(activity, accounts, first);
      }
      final candidate = _resolveBackup(activity, first, id);
      if (candidate == null ||
          found.any((previous) =>
              InstanceActivityPreferences.sameOrigin(previous, candidate))) {
        return false;
      }
      found.add(candidate);
      return true;
    }).toList();
  }

  Future<T?> _choose<T>(
    String title,
    List<_Option<T>> options, {
    T? selected,
    String? help,
  }) =>
      showDialog<T>(
        context: context,
        useRootNavigator: false,
        animationStyle: AppMotion.dialogStyle(context),
        builder: (context) => PlayerModalBackHandler(
          child: Shortcuts(
            shortcuts: _remoteSelect,
            child: SimpleDialog(
              title: Text(title),
              children: [
                if (help != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
                    child: Text(help),
                  ),
                if (options.isEmpty)
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: TextButton(
                      autofocus: true,
                      onPressed: () => Navigator.of(context).pop(),
                      child: Text(
                          MaterialLocalizations.of(context).closeButtonLabel),
                    ),
                  ),
                for (final (index, option) in options.indexed)
                  ListTile(
                    autofocus: widget.television && index == 0,
                    title: Text(option.label),
                    selected: option.value == selected,
                    trailing: option.value == selected
                        ? const Icon(Icons.check)
                        : null,
                    onTap: () => Navigator.of(context).pop(option.value),
                  ),
              ],
            ),
          ),
        ),
      );

  Future<void> _choosePrimary(_Accounts accounts) async {
    if (!_current || _saving || _openingChoice) return;
    final value = await _choose(
      _locals.instancesFirstChoice,
      [
        (value: '', label: _dynamicChoiceLabel(accounts.current)),
        for (final account in accounts.owned)
          (
            value: InstanceActivityPreferences.choiceId(account),
            label: savedAccountLabel(account, _locals),
          ),
      ],
      selected: _primary?.isEmpty == true ? null : _primary ?? '',
    );
    if (_current && value != null) {
      setState(() {
        _primary = value.isEmpty ? null : value;
        _announcement = null;
      });
    }
  }

  Future<void> _chooseBackup(_Accounts accounts, {int? replace}) async {
    if (!_current || _saving || _openingChoice) return;
    final activity = widget.activity!;
    final first = _editorPrimary(accounts, activity);
    _openingChoice = true;
    try {
      final available = await InstanceActivityPreferences.backupChoices(
          _owner, activity, first);
      if (!_current) return;
      final retained = [
        for (final (index, id) in _backups.indexed)
          if (index != replace && !InstanceActivityPreferences.isAutomatic(id))
            id,
      ];
      final used = retained
          .map((id) => _resolveBackup(activity, first, id))
          .nonNulls
          .toList();
      final replacingBest = replace == null &&
          _backups.contains(InstanceActivityPreferences.bestSaved);
      final options = <_Option<String>>[
        if (!replacingBest &&
            retained.isEmpty &&
            _canRank(activity, accounts, first)) ...[
          (
            value: InstanceActivityPreferences.bestSaved,
            label: _locals.playbackBackupInstanceBest
          ),
          (
            value: InstanceActivityPreferences.rankedSaved,
            label: _locals.instancesRankedBackups
          ),
        ],
        for (final account in available)
          if (!used.any((other) =>
              InstanceActivityPreferences.sameOrigin(other, account)))
            (
              value: InstanceActivityPreferences.choiceId(account),
              label: _backupLabel(account, accounts),
            ),
      ];
      final value = await _choose(
        replace == null
            ? _locals.instancesAddBackup
            : _locals.instancesReplaceBackup,
        options,
        help: options.isEmpty
            ? _locals.instancesNoEligibleBackup
            : (replacingBest ? _locals.instancesAutomaticReplacement : null),
      );
      if (!_current || value == null) return;
      setState(() {
        if (replace != null) {
          _backups[replace] = value;
        } else {
          if (replacingBest) {
            _backups.remove(InstanceActivityPreferences.bestSaved);
          }
          _backups.add(value);
        }
        _announcement = null;
      });
    } catch (_) {
      if (_current) _showError(_locals.itemlistErrorGeneric);
    } finally {
      _openingChoice = false;
    }
  }

  Server? _editorPrimary(_Accounts accounts, InstanceActivity activity) =>
      InstanceActivityPreferences.resolvePrimary(
        _owner,
        activity,
        accounts.current,
        preference: InstanceActivityPreference(primaryChoice: _primary),
      );

  Future<void> _backupActions(_Accounts accounts, int index) async {
    if (!_current || _saving || _openingChoice) return;
    final action = await _choose(
      _locals.instancesBackupActions,
      [
        (value: _BackupAction.replace, label: _locals.instancesReplaceBackup),
        if (index > 0)
          (value: _BackupAction.up, label: _locals.musicQueueMoveUp),
        if (index < _backups.length - 1)
          (value: _BackupAction.down, label: _locals.musicQueueMoveDown),
        (value: _BackupAction.remove, label: _locals.instancesRemoveBackup),
      ],
    );
    if (!_current) return;
    switch (action) {
      case _BackupAction.replace:
        await _chooseBackup(accounts, replace: index);
      case _BackupAction.up:
        _move(index, index - 1, accounts);
      case _BackupAction.down:
        _move(index, index + 1, accounts);
      case _BackupAction.remove:
        setState(() {
          _backups.removeAt(index);
          _announcement = null;
        });
      case null:
        break;
    }
  }

  void _move(int from, int to, _Accounts accounts) {
    if (_saving || _openingChoice || from == to) return;
    final id = _backups[from];
    final total = _backups.length;
    final label = _backupName(id, widget.activity!, accounts);
    setState(() {
      _backups.insert(to, _backups.removeAt(from));
      _announcement = _locals.instancesBackupMoved(label, to + 1, total);
    });
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<void> _save() async {
    if (!_current || _saving || _openingChoice) return;
    setState(() => _saving = true);
    try {
      await InstanceActivityPreferences.save(
        _database,
        widget.activity!,
        InstanceActivityPreference(primaryChoice: _primary, backups: _backups),
      );
      if (mounted && _current) Navigator.of(context).pop();
    } catch (_) {
      if (_current) {
        _refresh();
        _showError(_locals.instancesSaveFailed);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _openAccounts({required bool add}) async {
    if (!_current || _saving || _openingChoice) return;
    try {
      if (add) {
        await addSavedInstance(context, television: widget.television);
      } else {
        await openSavedInstances(context, television: widget.television);
      }
    } catch (_) {
      if (_current) _showError(_locals.itemlistErrorGeneric);
    }
    if (_current) _refresh();
  }

  Future<void> _openEditor(InstanceActivity activity) async {
    await openInstancesSettings(context,
        television: widget.television, activity: activity);
    if (_current) _refresh();
  }

  Future<void> _editSharingInstance() async {
    if (!_current || _saving || _openingChoice) return;
    _openingChoice = true;
    final initial =
        _owner.getSettings(sharingInstanceUrlSettingName)?.value ?? '';
    var address = initial;
    final form = GlobalKey<FormState>();
    try {
      final choice = await showDialog<String>(
        context: context,
        useRootNavigator: false,
        animationStyle: AppMotion.dialogStyle(context),
        builder: (context) {
          void save() {
            if (form.currentState!.validate()) {
              Navigator.pop(
                  context,
                  address.trim().isEmpty
                      ? ''
                      : AddServerCubit.normalizeUrl(address)!);
            }
          }

          return PlayerModalBackHandler(
            child: AlertDialog(
              scrollable: true,
              title: Text(_locals.sharingInstance),
              content: Form(
                key: form,
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(_locals.sharingInstanceHelp),
                  const SizedBox(height: 16),
                  TextFormField(
                    initialValue: initial,
                    autofocus: widget.television,
                    decoration:
                        InputDecoration(labelText: _locals.instanceAddress),
                    autocorrect: false,
                    enableSuggestions: false,
                    enableIMEPersonalizedLearning: false,
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.done,
                    onFieldSubmitted: (_) => save(),
                    onChanged: (value) => address = value,
                    validator: (value) => value != null &&
                            value.trim().isNotEmpty &&
                            AddServerCubit.normalizeUrl(value) == null
                        ? _locals.instanceAddressError
                        : null,
                  ),
                ]),
              ),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(_locals.cancel)),
                FilledButton(onPressed: save, child: Text(_locals.save)),
              ],
            ),
          );
        },
      );
      if (choice == null || !_current || choice == initial) return;
      if (choice.isEmpty) {
        await _owner.deleteSetting(sharingInstanceUrlSettingName);
      } else {
        await _owner
            .saveSetting(SettingsValue(sharingInstanceUrlSettingName, choice));
      }
      if (_current) setState(() {});
    } catch (_) {
      if (_current) _showError(_locals.instancesSaveFailed);
    } finally {
      _openingChoice = false;
    }
  }

  String _backupName(String id, InstanceActivity activity, _Accounts accounts) {
    if (id == InstanceActivityPreferences.bestSaved) {
      return _locals.playbackBackupInstanceBest;
    }
    if (id == InstanceActivityPreferences.rankedSaved) {
      return _locals.instancesRankedBackups;
    }
    final server = InstanceActivityPreferences.resolveChoice(
      _owner,
      id,
      allowSharedPlayback: activity != InstanceActivity.downloads,
    );
    return server == null
        ? _locals.instancesUnavailable
        : _backupLabel(server, accounts);
  }

  String _summary(InstanceActivity activity, _Accounts accounts) {
    final pref = InstanceActivityPreferences.preference(_owner, activity);
    final first = InstanceActivityPreferences.resolvePrimary(
      _owner,
      activity,
      accounts.current,
      preference: pref,
    );
    final available =
        _availableBackups(activity, accounts, first, pref.backups);
    final backups = [
      for (final (index, id) in pref.backups.indexed)
        available[index]
            ? _backupName(id, activity, accounts)
            : _locals.instancesUnavailable,
    ];
    return _locals.instancesChoiceSummary(
      first == null
          ? (pref.primaryChoice == null
              ? _locals.instancesNoCurrent
              : _locals.instancesUnavailable)
          : savedAccountLabel(first, _locals),
      backups.isEmpty
          ? _locals.instancesNoBackups
          : pref.backups.singleOrNull == InstanceActivityPreferences.rankedSaved
              ? backups.single
              : _locals.instancesBackupSummary(
                  backups.length, backups.join(', ')),
    );
  }

  Widget _overview(_Accounts accounts) => ListView(
        children: [
          ListTile(
            leading: const Icon(Icons.account_circle_outlined),
            title: Text(accounts.profileNames[_owner.profileId] ??
                PersonProfile.defaultProfile.name),
            subtitle: Text(accounts.current == null
                ? _locals.instancesNoCurrent
                : _locals.currentServer(_currentLabel(accounts.current))),
          ),
          for (final activity in InstanceActivity.values)
            ListTile(
              autofocus:
                  widget.television && activity == InstanceActivity.video,
              leading: Icon(_activityIcon(activity)),
              title: Text(_activityLabel(activity)),
              subtitle: Text(_summary(activity, accounts)),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _openEditor(activity),
            ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.share_outlined),
            title: Text(_locals.sharingInstance),
            subtitle: Text(
                _owner.getSettings(sharingInstanceUrlSettingName)?.value ??
                    _locals.instancesUseCurrent),
            trailing: const Icon(Icons.chevron_right),
            onTap: _editSharingInstance,
          ),
          ListTile(
            leading: const Icon(Icons.replay),
            title: Text(_locals.instancesPlaybackRecovery),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => showInstancePlaybackRecovery(context,
                television: widget.television),
          ),
          ListTile(
            leading: const Icon(Icons.dns_outlined),
            title: Text(_locals.instancesManageSavedAccounts),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _openAccounts(add: false),
          ),
        ],
      );

  Widget _editor(_Accounts accounts, InstanceActivity activity) {
    final first = _editorPrimary(accounts, activity);
    final ranked =
        _backups.singleOrNull == InstanceActivityPreferences.rankedSaved;
    final available = _availableBackups(activity, accounts, first, _backups);
    final valid =
        (_primary == null || first != null) && available.every((item) => item);
    final onSave = _changed && valid && !_saving ? _save : null;
    final editor = Column(
      children: [
        if (_saving) const LinearProgressIndicator(),
        Expanded(
          child: ReorderableListView(
            buildDefaultDragHandles: false,
            header: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ListTile(
                  autofocus: widget.television,
                  title: Text(_locals.instancesFirstChoice),
                  subtitle: Text(_primary == null
                      ? _dynamicChoiceLabel(accounts.current)
                      : first == null
                          ? _locals.instancesUnavailable
                          : savedAccountLabel(first, _locals)),
                  trailing: Icon(_primary != null && first == null
                      ? Icons.edit_outlined
                      : Icons.chevron_right),
                  onTap: _saving ? null : () => _choosePrimary(accounts),
                ),
                const Divider(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                  child: Text(
                    _locals.instancesBackupOrder,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                if (activity == InstanceActivity.downloads)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text(_locals.instancesDownloadLimit),
                  ),
                if (_backups.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                    child: Text(_locals.instancesNoBackups),
                  ),
              ],
            ),
            onReorder: (from, to) =>
                _move(from, to > from ? to - 1 : to, accounts),
            footer: Column(
              children: [
                if (!ranked)
                  ListTile(
                    leading: const Icon(Icons.add),
                    title: Text(_locals.instancesAddBackup),
                    onTap: _saving ? null : () => _chooseBackup(accounts),
                  ),
                if (activity != InstanceActivity.downloads &&
                    _backups.isNotEmpty)
                  TestAllBackups(
                      activity: activity, enabled: !_saving && !_changed),
                if (accounts.owned.length <= 1)
                  ListTile(
                    leading: const Icon(Icons.dns_outlined),
                    title: Text(_locals.instancesAddInstance),
                    onTap: _saving ? null : () => _openAccounts(add: true),
                  ),
              ],
            ),
            children: [
              for (final (index, id) in _backups.indexed)
                _backupTile(id, index, activity, accounts, available[index]),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                liveRegion: true,
                child: Text(_announcement ?? ''),
              ),
              if (!valid) Text(_locals.instancesRepairChoices),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: FilledButton(
                  onPressed: onSave,
                  child: Text(_locals.save),
                ),
              ),
            ],
          ),
        ),
      ],
    );
    return UnsavedSettingsGuard(
        changed: _changed, saving: _saving, onSave: onSave, child: editor);
  }

  Widget _backupTile(
    String id,
    int index,
    InstanceActivity activity,
    _Accounts accounts,
    bool available,
  ) {
    final position =
        _locals.instancesBackupPosition(index + 1, _backups.length);
    final name = _backupName(id, activity, accounts);
    return ListTile(
      key: ValueKey(
          (id, _backups.take(index).where((item) => item == id).length)),
      title: Text(available ? name : _locals.instancesUnavailable),
      subtitle: Text(
        id == InstanceActivityPreferences.rankedSaved && available
            ? _locals.instancesRankedBackupsHelp
            : available || name == _locals.instancesUnavailable
                ? position
                : '$name · $position',
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!widget.television && _backups.length > 1)
            ReorderableDragStartListener(
              index: index,
              enabled: !_saving,
              child: const SizedBox.square(
                dimension: 48,
                child: Icon(Icons.drag_handle),
              ),
            ),
          Tooltip(
            message: _locals.instancesBackupActions,
            child: const Icon(Icons.more_vert),
          ),
        ],
      ),
      onTap: _saving ? null : () => _backupActions(accounts, index),
    );
  }

  @override
  Widget build(BuildContext context) {
    final activity = widget.activity;
    final page = Shortcuts(
      shortcuts: _remoteSelect,
      child: Scaffold(
        appBar: AppBar(
          title: Text(
              activity == null ? _locals.instances : _activityLabel(activity)),
        ),
        body: SafeArea(
          child: FutureBuilder<_Accounts>(
            future: _accounts,
            builder: (context, snapshot) {
              final data = snapshot.data;
              final Widget content;
              if (activity != null &&
                  data != null &&
                  _current &&
                  !snapshot.hasError) {
                content = _editor(data, activity);
              } else {
                content = UnsavedSettingsGuard(
                  changed: _current && _changed,
                  saving: _saving,
                  onSave: null,
                  child: switch (snapshot) {
                    _ when !_current || snapshot.hasError => Center(
                        child: FilledButton(
                          autofocus: widget.television,
                          onPressed: _current ? _refresh : null,
                          child: Text(_locals.retry),
                        ),
                      ),
                    _ when data == null => const Center(
                        child: MotionLoadingIndicator(
                            child: CircularProgressIndicator())),
                    _ => _overview(data),
                  },
                );
              }
              return widget.television ? TvOverscan(child: content) : content;
            },
          ),
        ),
      ),
    );
    final app = context.read<AppCubit?>();
    return app == null
        ? page
        : BlocListener<AppCubit, AppState>(
            bloc: app,
            listenWhen: (previous, current) =>
                previous.server != current.server ||
                previous.profileId != current.profileId,
            listener: (_, __) => _refresh(),
            child: page,
          );
  }
}
