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
  const SponsorSkipNoticeView({super.key, this.actionFocus, this.dismissFocus});

  final FocusNode? actionFocus;
  final FocusNode? dismissFocus;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<SponsorSkipNotice?>(
      valueListenable:
          context.select((PlayerCubit player) => player.sponsorSkipNotice),
      builder: (context, notice, _) => notice == null
          ? const SizedBox.shrink()
          : _Notice(
              key: ObjectKey(notice),
              notice: notice,
              actionFocus: actionFocus,
              dismissFocus: dismissFocus),
    );
  }
}

class _Notice extends StatefulWidget {
  const _Notice(
      {super.key,
      required this.notice,
      required this.actionFocus,
      required this.dismissFocus});

  final SponsorSkipNotice notice;
  final FocusNode? actionFocus;
  final FocusNode? dismissFocus;

  @override
  State<_Notice> createState() => _NoticeState();
}

class _NoticeState extends State<_Notice> {
  static const _dwell = Duration(seconds: 10);
  static const _focusedDwell = Duration(seconds: 30);
  Duration get _elapsed => DateTime.now().difference(widget.notice.createdAt);
  late bool _expired = _elapsed >= _dwell;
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
    if (_expired || (_accessible && widget.notice.canReplay)) return;
    final remaining = (_focused ? _focusedDwell : _dwell) - _elapsed;
    _timer = Timer(remaining, () => setState(() => _expired = true));
  }

  KeyEventResult _activateOnSelect(KeyEvent event, VoidCallback activate) {
    if (!isOk(event.logicalKey, physicalKeyboardKey: event.physicalKey)) {
      return KeyEventResult.ignored;
    }
    if (event is KeyUpEvent) activate();
    return KeyEventResult.handled;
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
    void dismiss() =>
        context.read<PlayerCubit>().dismissSponsorSkipNotice(notice);

    return Focus(
      canRequestFocus: false,
      onFocusChange: (focused) {
        _focused = focused;
        _scheduleExpiry();
      },
      child: Padding(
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
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context)
                          .textTheme
                          .bodyMedium
                          ?.copyWith(color: colors.onInverseSurface)),
                ),
                if (notice.canReplay)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Focus(
                          canRequestFocus: false,
                          onKeyEvent: (_, event) =>
                              _activateOnSelect(event, replay),
                          child: FilledButton.tonal(
                            focusNode: widget.actionFocus,
                            onPressed: replay,
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(48, 48),
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 8),
                            ),
                            child: Text(locals.sponsorPlayOnce,
                                textAlign: TextAlign.center),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Focus(
                        canRequestFocus: false,
                        onKeyEvent: (_, event) =>
                            _activateOnSelect(event, dismiss),
                        child: IconButton.filledTonal(
                          focusNode: widget.dismissFocus,
                          tooltip: MaterialLocalizations.of(context)
                              .closeButtonTooltip,
                          onPressed: dismiss,
                          icon: const Icon(Icons.close),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
