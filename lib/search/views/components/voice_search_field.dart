import 'dart:async';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import 'voice_input.dart';

enum VoiceSearchMode { filter, online, liveOnline }

/// Voice input for a search field, including custom TV and form layouts.
class VoiceSearchInput extends StatefulWidget {
  const VoiceSearchInput({
    super.key,
    required this.builder,
    this.microphoneKey,
    this.controller,
    this.focusNode,
    this.onChanged,
    this.onVoiceInput,
    this.scope,
    this.mode = VoiceSearchMode.filter,
    this.enabled = true,
    this.maxLength,
  });

  final TextEditingController? controller;
  final FocusNode? focusNode;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onVoiceInput;
  final Object? scope;
  final VoiceSearchMode mode;
  final bool enabled;
  final int? maxLength;
  final Key? microphoneKey;
  final Widget Function(TextEditingController controller, Widget? microphone)
      builder;

  @override
  State<VoiceSearchInput> createState() => _VoiceSearchInputState();
}

class _VoiceSearchInputState extends State<VoiceSearchInput> {
  TextEditingController? _owned;
  TextEditingController get _controller =>
      widget.controller ?? (_owned ??= TextEditingController());
  bool _available = false;
  bool _pending = false;
  bool _recognizing = false;
  bool _retired = false;

  @override
  void dispose() {
    _owned?.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    unawaited(_checkAvailability());
  }

  Future<void> _checkAvailability() async {
    if (await voiceInputAvailable() && mounted) {
      setState(() => _available = true);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = TickerMode.of(context);
    final routeCurrent = ModalRoute.isCurrentOf(context) != false;
    // Our own consent dialog covers the route before recognition starts.
    if (_pending && (!visible || (_recognizing && !routeCurrent))) {
      _retired = true;
    }
  }

  @override
  void didUpdateWidget(VoiceSearchInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled ||
        oldWidget.scope != widget.scope ||
        oldWidget.mode != widget.mode ||
        oldWidget.maxLength != widget.maxLength ||
        oldWidget.controller != widget.controller) {
      _retired = true;
    }
  }

  Future<void> _start() async {
    if (_pending || !widget.enabled) return;
    final app = context.read<AppCubit?>();
    final session = app?.state;
    final route = ModalRoute.of(context);
    final controller = _controller;
    final draft = controller.text;

    bool current() {
      if (!mounted ||
          _retired ||
          !TickerMode.of(context) ||
          route?.isCurrent == false ||
          app?.isClosed == true) {
        return false;
      }
      if (app == null || session == null) return true;
      final active = app.state;
      return active.profileId == session.profileId &&
          active.sessionRevision == session.sessionRevision &&
          active.server == session.server &&
          !active.globalLoading &&
          !active.sessionRecoveryRequired;
    }

    void checkDraft() {
      if (controller.text != draft) _retired = true;
    }

    _pending = true;
    _retired = false;
    controller.addListener(checkDraft);
    try {
      final transcript = await requestVoiceInput(
        context,
        isCurrent: current,
        collectionFilter: widget.mode == VoiceSearchMode.filter,
        onConsent: () {
          setState(() => _recognizing = true);
          final focus = widget.focusNode ?? FocusScope.of(context);
          if (focus.hasFocus) focus.unfocus();
        },
      );
      if (transcript == null || !current()) return;
      final limit = widget.maxLength;
      final text = limit == null
          ? transcript
          : transcript.characters.take(limit).toString();
      if (widget.mode == VoiceSearchMode.liveOnline) {
        if (!mounted) return;
        setState(() => _recognizing = false);
        final confirmed = await confirmVoiceSearch(
          context,
          message: text,
          action: AppLocalizations.of(context)!.search,
        );
        if (!confirmed || !current()) return;
      }
      if (widget.onVoiceInput case final apply?) {
        apply(text);
      } else {
        controller.value = TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        );
        widget.onChanged?.call(text);
      }
    } finally {
      controller.removeListener(checkDraft);
      if (mounted && _recognizing) setState(() => _recognizing = false);
      _pending = false;
    }
  }

  @override
  Widget build(BuildContext context) => widget.builder(
        _controller,
        _available
            ? IconButton(
                key: widget.microphoneKey,
                tooltip: AppLocalizations.of(context)!.musicVoiceSearch,
                onPressed: widget.enabled && !_recognizing ? _start : null,
                icon: const Icon(Icons.mic),
              )
            : null,
      );
}

class VoiceSearchField extends StatelessWidget {
  const VoiceSearchField({
    super.key,
    this.fieldKey,
    this.microphoneKey,
    this.scope,
    this.controller,
    this.focusNode,
    this.mode = VoiceSearchMode.filter,
    this.autofocus = false,
    this.enabled = true,
    this.enableIMEPersonalizedLearning = true,
    this.maxLength,
    this.textCapitalization = TextCapitalization.none,
    this.textInputAction = TextInputAction.search,
    this.scrollPadding = const EdgeInsets.all(20),
    this.onTap,
    this.onChanged,
    this.onSubmitted,
    this.onVoiceInput,
    required this.decoration,
  });

  final Key? fieldKey;
  final Key? microphoneKey;
  final Object? scope;
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final VoiceSearchMode mode;
  final bool autofocus;
  final bool enabled;
  final bool enableIMEPersonalizedLearning;
  final int? maxLength;
  final TextCapitalization textCapitalization;
  final TextInputAction textInputAction;
  final EdgeInsets scrollPadding;
  final GestureTapCallback? onTap;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final ValueChanged<String>? onVoiceInput;
  final InputDecoration decoration;

  @override
  Widget build(BuildContext context) => VoiceSearchInput(
        controller: controller,
        focusNode: focusNode,
        mode: mode,
        enabled: enabled,
        maxLength: maxLength,
        scope: scope,
        microphoneKey: microphoneKey,
        onChanged: onChanged,
        onVoiceInput: onVoiceInput,
        // Android reads personalized learning when it attaches the keyboard.
        builder: (input, microphone) => KeyedSubtree(
          key: ValueKey(enableIMEPersonalizedLearning),
          child: TextField(
            key: fieldKey,
            controller: input,
            focusNode: focusNode,
            autofocus: autofocus,
            enabled: enabled,
            enableIMEPersonalizedLearning: enableIMEPersonalizedLearning,
            maxLength: maxLength,
            textCapitalization: textCapitalization,
            textInputAction: textInputAction,
            scrollPadding: scrollPadding,
            onTap: onTap,
            onChanged: onChanged,
            onSubmitted: onSubmitted,
            decoration: microphone == null
                ? decoration
                : decoration.copyWith(prefixIcon: microphone),
          ),
        ),
      );
}
