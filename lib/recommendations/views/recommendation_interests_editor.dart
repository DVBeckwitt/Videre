import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../globals.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../subscription_management/services/subscription_account.dart';
import '../../utils/motion.dart';
import '../recommendation_service.dart';
import '../subscription_recommendations.dart';
import '../subscription_revision.dart';

Future<void> showRecommendationInterestsEditor(BuildContext context,
        {required RecommendationService service,
        required RecommendationDomain domain}) =>
    showDialog<void>(
      context: context,
      useRootNavigator: false,
      animationStyle: AppMotion.dialogStyle(context),
      builder: (context) =>
          _RecommendationInterestsEditor(service: service, domain: domain),
    );

class _RecommendationInterestsEditor extends StatefulWidget {
  final RecommendationService service;

  final RecommendationDomain domain;

  const _RecommendationInterestsEditor(
      {required this.service, required this.domain});

  @override
  State<_RecommendationInterestsEditor> createState() =>
      _RecommendationInterestsEditorState();
}

class _RecommendationInterestsEditorState
    extends State<_RecommendationInterestsEditor> {
  late final _originalPersonal =
      widget.service.explicitInterests(widget.domain);
  late final _originalSubscriptions =
      widget.service.subscriptionInterests(widget.domain);
  late final _personal =
      TextEditingController(text: _originalPersonal.join('\n'));
  late final _subscriptions =
      TextEditingController(text: _originalSubscriptions.join('\n'));
  late final _generation = widget.service.generation(widget.domain);
  late final _interestsRevision =
      widget.service.interestsRevision(widget.domain);
  (int, int)? _importRevision;
  (int, int) get _currentRoster => (
        recommendationSubscriptionRevision.value,
        SubscriptionAccount.revision.value
      );
  String? _importMessage;
  bool _loading = false;
  bool _saving = false;
  bool _saveFailed = false;
  late bool _showSubscriptions = _originalSubscriptions.isNotEmpty;

  bool get _current =>
      widget.service.isCurrent &&
      widget.service.generation(widget.domain) == _generation &&
      widget.service.interestsRevision(widget.domain) == _interestsRevision;

  @override
  void dispose() {
    _personal.dispose();
    _subscriptions.dispose();
    super.dispose();
  }

  List<String> _keywords(TextEditingController field) {
    final seen = <String>{};
    return field.text
        .split('\n')
        .map((line) => line.trim().replaceAll(RegExp(r'\s+'), ' '))
        .where((word) => word.isNotEmpty && seen.add(word.toLowerCase()))
        .toList();
  }

  String? _error(List<String> keywords, AppLocalizations locals) {
    if (keywords.length > maximumRecommendationInterests) {
      return locals.recommendationKeywordLimit(maximumRecommendationInterests);
    }
    if (keywords
        .any((word) => word.length > maximumRecommendationInterestLength)) {
      return locals.recommendationKeywordLengthLimit(
          maximumRecommendationInterestLength);
    }
    return null;
  }

  Future<void> _import() async {
    if (_loading || _saving || !_current) return;
    final locals = AppLocalizations.of(context)!;
    final revision = _currentRoster;
    setState(() {
      _loading = true;
      _importMessage = null;
    });
    try {
      final source = SubscriptionRecommendationSource(db);
      bool current() => mounted && _current;
      final suggestions = widget.domain == RecommendationDomain.music
          ? await source.suggestMusicInterests(isCurrent: current)
          : await source.suggestVideoInterests(isCurrent: current);
      if (!mounted || !_current) return;
      if (revision != _currentRoster) {
        setState(() => _importMessage =
            locals.recommendationSubscriptionKeywordsUnavailable);
        return;
      }
      // A new account or roster can replace a previous unsaved preview.
      final replacePreview =
          _importRevision != null && _importRevision != revision;
      final existing =
          replacePreview ? _originalSubscriptions : _keywords(_subscriptions);
      final combined = [...existing];
      final seen = {...existing, ..._keywords(_personal)}
          .map((word) => word.toLowerCase())
          .toSet();
      var full = false;
      for (final word in suggestions) {
        if (!seen.add(word.toLowerCase())) continue;
        if (combined.length >= maximumRecommendationInterests) {
          full = true;
          break;
        }
        combined.add(word);
      }
      setState(() {
        _importRevision = revision;
        if (replacePreview || combined.length != existing.length) {
          _subscriptions.text = combined.join('\n');
          _showSubscriptions = combined.isNotEmpty;
        }
        if (suggestions.isEmpty) {
          _importMessage = locals.recommendationNoSubscriptionKeywords;
        } else if (full) {
          _importMessage =
              locals.recommendationImportFull(maximumRecommendationInterests);
        } else if (combined.length == existing.length) {
          _importMessage = locals.recommendationSubscriptionKeywordsCurrent;
        }
      });
    } on Object {
      if (mounted) {
        setState(() => _importMessage =
            locals.recommendationSubscriptionKeywordsUnavailable);
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save() async {
    if (_saving || _loading || !_current) return;
    final personal = _keywords(_personal);
    final subscriptions = _keywords(_subscriptions);
    final locals = AppLocalizations.of(context)!;
    if (_error(personal, locals) != null ||
        _error(subscriptions, locals) != null) {
      return;
    }
    final importChanged = !listEquals(subscriptions, _originalSubscriptions);
    if (importChanged &&
        _importRevision != null &&
        _importRevision != _currentRoster) {
      setState(() => _importMessage = locals.recommendationInterestsChanged);
      return;
    }
    setState(() {
      _saving = true;
      _saveFailed = false;
    });
    try {
      await widget.service.setInterests(
        widget.domain,
        explicitInterests:
            listEquals(personal, _originalPersonal) ? null : personal,
        subscriptionInterests: importChanged ? subscriptions : null,
        expectedGeneration: _generation,
        expectedInterestsRevision: _interestsRevision,
      );
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop();
      }
    } on Object {
      if (mounted) setState(() => _saveFailed = true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _field(TextEditingController controller, String label, String? error,
          {String? hint}) =>
      TextField(
        controller: controller,
        enabled: !_saving && _current,
        minLines: 2,
        maxLines: 5,
        keyboardType: TextInputType.multiline,
        onChanged: (_) => setState(() => _saveFailed = false),
        decoration: InputDecoration(
          labelText: label,
          floatingLabelBehavior: FloatingLabelBehavior.always,
          border: const OutlineInputBorder(),
          hintText: hint,
          suffixIcon: controller.text.isEmpty
              ? null
              : IconButton(
                  tooltip: AppLocalizations.of(context)!
                      .recommendationClearKeywords(label),
                  icon: const Icon(Icons.clear),
                  onPressed: _saving || !_current
                      ? null
                      : () => setState(controller.clear),
                ),
          errorText: error,
          errorMaxLines: 3,
        ),
      );

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    return ListenableBuilder(
      listenable: widget.service.changes,
      builder: (context, _) {
        final personal = _keywords(_personal);
        final subscriptions = _keywords(_subscriptions);
        final personalError = _error(personal, locals);
        final subError = _error(subscriptions, locals);
        final dirty = !listEquals(personal, _originalPersonal) ||
            !listEquals(subscriptions, _originalSubscriptions);
        return AlertDialog(
          title: Text(widget.domain == RecommendationDomain.music
              ? locals.musicInterestsTitle
              : locals.videoInterestsTitle),
          scrollable: true,
          content: SizedBox(
            width: 440,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(locals.recommendationKeywordInstructions),
                Text(locals.recommendationKeywordDiscoveryHint),
                const SizedBox(height: 12),
                _field(_personal, locals.recommendationPersonalKeywords,
                    personalError,
                    hint: widget.domain == RecommendationDomain.music
                        ? locals.musicKeywordExample
                        : locals.videoKeywordExample),
                const SizedBox(height: 16),
                Text(widget.domain == RecommendationDomain.music
                    ? locals.musicSubscriptionKeywordsHint
                    : locals.videoSubscriptionKeywordsHint),
                const SizedBox(height: 8),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.subscriptions_outlined),
                    onPressed:
                        _loading || _saving || !_current ? null : _import,
                    label: Text(locals.recommendationUseSubscriptions),
                  ),
                ),
                if (_loading) const LinearProgressIndicator(),
                if (_importMessage case final message?)
                  Semantics(liveRegion: true, child: Text(message)),
                if (_showSubscriptions) ...[
                  const SizedBox(height: 12),
                  _field(_subscriptions,
                      locals.recommendationSubscriptionKeywords, subError),
                ],
                if (!widget.service.learningEnabled(widget.domain))
                  Text(locals.recommendationInterestsPausedHint),
                if (!_current || _saveFailed)
                  Semantics(
                      liveRegion: true,
                      child: Text(
                          _current
                              ? locals.recommendationError
                              : locals.recommendationInterestsChanged,
                          style: TextStyle(
                              color: Theme.of(context).colorScheme.error))),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: _saving ? null : () => Navigator.pop(context),
                child: Text(locals.cancel)),
            FilledButton(
                onPressed: _current &&
                        dirty &&
                        !_loading &&
                        !_saving &&
                        personalError == null &&
                        subError == null
                    ? _save
                    : null,
                child: Text(locals.save)),
          ],
        );
      },
    );
  }
}
