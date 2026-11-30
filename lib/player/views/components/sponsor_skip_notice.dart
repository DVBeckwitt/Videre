import 'dart:async';

import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/models/sponsor_skip_notice.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/utils.dart' show isOk;
import 'package:clipious/videos/models/sponsor_segment_types.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

class SponsorSkipNoticeView extends StatelessWidget {
  const SponsorSkipNoticeView({super.key, this.actionFocus});

  final FocusNode? actionFocus;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<SponsorSkipNotice?>(
      valueListenable:
          context.select((PlayerCubit player) => player.sponsorSkipNotice),
      builder: (context, notice, _) => notice == null
          ? const SizedBox.shrink()
          : _Notice(
              key: ObjectKey(notice), notice: notice, actionFocus: actionFocus),
    );
  }
}

class _Notice extends StatefulWidget {
  const _Notice({super.key, required this.notice, required this.actionFocus});

  final SponsorSkipNotice notice;
  final FocusNode? actionFocus;

  @override
  State<_Notice> createState() => _NoticeState();
}

class _NoticeState extends State<_Notice> {
  static const _dwell = Duration(seconds: 10);
  Duration get _remaining =>
      _dwell - DateTime.now().difference(widget.notice.createdAt);
  late bool _expired = _remaining <= Duration.zero;
  Timer? _timer;
  bool _focused = false;
  bool _accessible = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _accessible = MediaQuery.accessibleNavigationOf(context);
    _scheduleExpiry();
  }

  void _scheduleExpiry() {
    _timer?.cancel();
    if (_expired || _focused || (_accessible && widget.notice.canReplay))
      return;
    _timer = Timer(_remaining, () => setState(() => _expired = true));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_expired) return const SizedBox.shrink();
    final locals = AppLocalizations.of(context)!;
    final notice = widget.notice;
    final categories = notice.categories
        .map((type) => SponsorSegmentType.getLabel(type, locals))
        .join(', ');
    final label = categories.isEmpty
        ? locals.sponsorSkippedSegment
        : locals.sponsorSkippedCategory(categories);
    final colors = Theme.of(context).colorScheme;
    void replay() => context.read<PlayerCubit>().playSponsorOnce(notice);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Material(
        color: colors.inverseSurface,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(12, 4, 8, 4),
          child: Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              Semantics(
                liveRegion: true,
                child: Text(label,
                    style: Theme.of(context)
                        .textTheme
                        .bodyMedium
                        ?.copyWith(color: colors.onInverseSurface)),
              ),
              if (notice.canReplay)
                Focus(
                  canRequestFocus: false,
                  onKeyEvent: (_, event) {
                    if (!isOk(event.logicalKey,
                        physicalKeyboardKey: event.physicalKey)) {
                      return KeyEventResult.ignored;
                    }
                    if (event is KeyUpEvent) replay();
                    return KeyEventResult.handled;
                  },
                  child: FilledButton.tonal(
                    focusNode: widget.actionFocus,
                    onFocusChange: (focused) {
                      _focused = focused;
                      _scheduleExpiry();
                    },
                    onPressed: replay,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    child: Text(locals.sponsorPlayOnce),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
