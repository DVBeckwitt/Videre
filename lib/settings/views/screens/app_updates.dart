import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../utils.dart' show selectKeys;
import '../../../utils/views/tv/components/tv_overscan.dart';
import '../../states/settings.dart';

String appUpdatesSummary(AppLocalizations locals, SettingsState state) {
  final version = state.appUpdateStatus?.available;
  return version == null
      ? locals.appUpdatesSummary
      : locals.appUpdatesAvailable(version);
}

void openAppUpdates(BuildContext context, {bool television = false}) {
  Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => AppUpdatesScreen(television: television)));
}

class AppUpdatesScreen extends StatefulWidget {
  const AppUpdatesScreen({super.key, required this.television, this.focusNode});
  final bool television;
  final FocusNode? focusNode;

  @override
  State<AppUpdatesScreen> createState() => _AppUpdatesScreenState();
}

class _AppUpdatesScreenState extends State<AppUpdatesScreen> {
  bool _busy = false;
  bool _failed = false;
  bool? _copied;

  Future<void> _toggle(bool enabled) async {
    try {
      await context.read<SettingsCubit>().setAppUpdateChecks(enabled);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _check() async {
    setState(() {
      _busy = true;
      _copied = null;
    });
    final ok = await context.read<SettingsCubit>().checkForAppUpdate();
    if (mounted) {
      setState(() {
        _busy = false;
        _failed = !ok;
      });
    }
  }

  Future<void> _copy(Uri release) async {
    try {
      await Clipboard.setData(ClipboardData(text: release.toString()));
      if (mounted) setState(() => _copied = true);
    } catch (_) {
      if (mounted) setState(() => _copied = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final settings = context.watch<SettingsCubit>();
    final state = settings.state;
    final installed = state.packageInfo.version;
    final status = state.appUpdateStatus;
    final content = ListView(
      padding: const EdgeInsets.all(16),
      children: [
        ListTile(
          title: Text(locals.releaseNotesInstalledVersion(installed)),
          subtitle: Text(installed.contains('-beta.')
              ? locals.appUpdatesBeta
              : locals.appUpdatesStable),
        ),
        SwitchListTile(
          value: state.appUpdateChecks,
          title: Text(locals.appUpdatesAutomatic),
          subtitle: Text(locals.appUpdatesAutomaticHint),
          onChanged: _toggle,
        ),
        const SizedBox(height: 12),
        Center(
          child: FilledButton.tonalIcon(
            focusNode: widget.focusNode,
            autofocus: widget.television,
            onPressed: _busy ? null : _check,
            icon: _busy
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh),
            label: Text(locals.appUpdatesCheck),
          ),
        ),
        if (!_busy && (_failed || status?.failed == true))
          ListTile(title: Text(locals.appUpdatesFailed))
        else if (!_busy && status != null && status.available == null)
          ListTile(title: Text(locals.appUpdatesCurrent)),
        if (status?.release case final release?) ...[
          const Divider(height: 32),
          ListTile(
            title: Text(appUpdatesSummary(locals, state)),
            subtitle: Text(locals.externalLinkCopyHelp),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: SelectableText(release.toString()),
          ),
          Center(
            child: TextButton.icon(
              onPressed: () => _copy(release),
              icon: const Icon(Icons.copy_outlined),
              label: Text(locals.appUpdatesCopy),
            ),
          ),
          if (_copied != null)
            Center(
                child: Text(_copied!
                    ? locals.externalLinkCopied
                    : locals.externalLinkCopyFailed)),
        ],
      ],
    );
    return Scaffold(
      appBar: AppBar(title: Text(locals.appUpdates)),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: widget.television
                ? Shortcuts(shortcuts: {
                    for (final key in selectKeys)
                      SingleActivator(key): const ActivateIntent()
                  }, child: TvOverscan(child: content))
                : content,
          ),
        ),
      ),
    );
  }
}
