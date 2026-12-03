import 'package:clipious/utils/motion.dart';
import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/content_filter/community_filter.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:gap/gap.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/main.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/cannot_add_server_error.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/models/errors/missing_software_key.dart';
import 'package:clipious/settings/models/errors/server_already_exists.dart';
import 'package:clipious/settings/models/errors/wrong_thumbnail_url.dart';
import 'package:clipious/settings/states/add_server.dart';
import 'package:clipious/settings/states/server_list_settings.dart';
import 'package:clipious/settings/states/server_settings.dart';
import 'package:clipious/settings/views/components/community_filter_choice.dart';
import 'package:clipious/settings/views/components/media_companion_dialog.dart';
import 'package:clipious/settings/views/components/public_instances.dart';
import 'package:clipious/settings/views/components/profile_picker.dart';
import 'package:clipious/settings/views/components/server_account_dialogs.dart';
import 'package:clipious/settings/views/components/add_server_options.dart';
import 'package:clipious/settings/views/screens/instances.dart';
import 'package:clipious/settings/views/screens/network_proxy.dart';
import 'package:clipious/utils.dart';
import 'package:clipious/utils/views/components/conditional_wrap.dart';
import 'package:clipious/utils/views/components/external_link.dart';
import 'package:clipious/videos/services/watch_history.dart';

import '../../../network/nerdvpn_access.dart';
import '../../services/gateway_auth.dart';
import '../../services/media_companion_probe.dart';

@RoutePage()
class AddServerScreen extends StatelessWidget {
  const AddServerScreen({super.key});

  static const instancesUrl = 'https://docs.invidious.io/instances/';

  static Future<void> _openExternalUrl(
          BuildContext context, Uri url, String title, String help) =>
      openExternalLink(context, url, title: title, help: help);

  static Future<void> openInstanceDirectory(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    return _openExternalUrl(context, Uri.parse(instancesUrl),
        locals.findPublicInstance, locals.instanceDirectoryHelp);
  }

  static Uri? instanceBrowserUrl(Server server, {String? videoId}) {
    final address = AddServerCubit.normalizeUrl(server.url);
    if (address == null) return null;
    final uri = Uri.parse(address);
    return videoId == null || videoId.isEmpty
        ? uri
        : uri.replace(
            path: '${uri.path}/watch',
            queryParameters: {'v': videoId, 'local': 'true'});
  }

  static String connectionAdvice(Object error, AppLocalizations locals) {
    if (error is NerdVpnAccessRequired && error.state == 'waiting') {
      return locals.nerdVpnAccessPending;
    }
    if (error is GatewaySignInFailed) return error.localizedMessage(locals);
    if (error is GatewayUnsupported || error is NerdVpnAccessRequired) {
      return error.toString();
    }
    if (error is InvidiousServiceError) {
      if (error.isRateLimited) {
        final delay = error.retryAfter;
        return delay != null && delay > Duration.zero
            ? locals
                .instanceRetryAfterHelp((delay.inMilliseconds / 1000).ceil())
            : locals.instanceRateLimitedHelp;
      }
      if (error.statusCode == 401) return locals.instanceUnauthorizedHelp;
      if (error.responseWasHtml) return locals.instanceBrowserChallengeHelp;
      if (error.statusCode == 403) return locals.instanceForbiddenHelp;
      if (error.statusCode != null &&
          error.statusCode! >= 200 &&
          error.statusCode! < 300) {
        return locals.instanceInvalidResponseHelp;
      }
    }
    if (error is TypeError) return locals.instanceInvalidResponseHelp;
    if (error is NerdVpnApiKeyException) return error.message;
    if (error is FormatException) return locals.instanceAddressInvalid;
    if (error is ServerAlreadyExists) {
      return locals.instanceAlreadySavedHelp;
    }
    if (error is TimeoutException) {
      return locals.instanceTimeoutHelp;
    }
    if (error is MissingSoftwareKeyError) {
      return locals.instanceApiHelp;
    }
    if (error is WrongThumbnailUrl) {
      return locals.instanceThumbnailHelp;
    }
    return locals.instanceConnectionHelp;
  }

  static Future<void> showConnectionHelp(BuildContext context,
      {String? videoId}) async {
    final locals = AppLocalizations.of(context)!;
    bool testing = false;
    String? result;
    Server? selectedServer;
    try {
      selectedServer = await db.getCurrentlySelectedServer();
    } catch (error) {
      result = connectionAdvice(error, locals);
    }
    if (!context.mounted) return;
    // Keep retries and browser links on the instance that failed.
    final server = selectedServer;
    final browserUrl =
        server == null ? null : instanceBrowserUrl(server, videoId: videoId);
    if (server != null && browserUrl == null) {
      result = locals.instanceAddressInvalid;
    }
    final manage = await showDialog<bool>(
        animationStyle: AppMotion.dialogStyle(context),
        context: context,
        builder: (dialogContext) {
          return StatefulBuilder(
              builder: (context, update) => AlertDialog(
                    title: Text(locals.connectionHelp),
                    content: SingleChildScrollView(
                        child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(locals.connectionHelpDescription),
                        const Gap(12),
                        Text(locals.instanceAccountSeparation),
                        if (result != null) ...[const Gap(12), Text(result!)],
                      ],
                    )),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.of(context).pop(),
                          child: Text(locals.cancel)),
                      TextButton(
                          onPressed: testing ||
                                  server == null ||
                                  browserUrl == null
                              ? null
                              : () async {
                                  update(() {
                                    testing = true;
                                    result = null;
                                  });
                                  try {
                                    await service
                                        .validateServer(server.url,
                                            server.headersForUrl(server.url))
                                        .timeout(const Duration(seconds: 15));
                                    if (!context.mounted) return;
                                    await service
                                        .getVideo(
                                            videoId == null || videoId.isEmpty
                                                ? setupSampleVideoId
                                                : videoId,
                                            serverOverride: server)
                                        .timeout(const Duration(seconds: 15));
                                    result = locals.instanceReachable;
                                  } catch (error) {
                                    result = connectionAdvice(error, locals);
                                  }
                                  if (context.mounted) {
                                    update(() => testing = false);
                                  }
                                },
                          child: Text(testing
                              ? locals.testingConnection
                              : locals.testConnection)),
                      TextButton(
                          onPressed: () => Navigator.of(context).pop(true),
                          child: Text(locals.chooseInstance)),
                      if (browserUrl != null)
                        TextButton(
                            onPressed: () => _openExternalUrl(
                                context,
                                browserUrl,
                                locals.externalLinkTitle,
                                locals.instanceBrowserHelp),
                            child: Text(locals.externalLinkTitle)),
                    ],
                  ));
        });
    if (manage == true && context.mounted) {
      await openInstancesSettings(context, television: isTv);
    }
  }

  static Future<void> _offerLibrarySignIn(
      BuildContext context, Server saved, AppCubit app, bool Function() current,
      {required bool television}) async {
    final locals = AppLocalizations.of(context)!;
    final link = await showDialog<bool>(
      context: context,
      animationStyle: AppMotion.dialogStyle(context),
      builder: (dialogContext) => AlertDialog(
        title: Text(locals.nerdVpnLinkLibraryTitle),
        content: Text(locals.nerdVpnLinkLibraryHelp),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(locals.nerdVpnKeepBrowsing)),
          FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(locals.nerdVpnLibrarySignIn)),
        ],
      ),
    );
    if (link != true || !context.mounted || !current()) return;
    final account = db.getAccount(saved.accountId);
    if (account == null ||
        account.url != saved.url ||
        hasHistoryAccount(account)) {
      return;
    }
    final settings = ServerSettingsState(server: account);
    if (!settings.usesNerdVpnAccountSignIn) return;
    final cubit = ServerSettingsCubit(settings, app);
    try {
      await runServerAccountAction(context, cubit.logInWithToken,
          television: television);
    } finally {
      await cubit.close();
    }
  }

  /// Both Settings and first-instance onboarding save the validated account
  /// on the route that opened setup, after the form returns successfully.
  static Future<Server?> openSetup(BuildContext context,
      {required bool television}) async {
    final router = AutoRouter.of(context);
    final providedCubit = context.read<ServerListSettingsCubit?>();
    final cubit = providedCubit ??
        ServerListSettingsCubit(
            ServerListSettingsState(dbServers: []), context.read<AppCubit>());
    final route = ModalRoute.of(context);
    final profileId = db.profileId;
    bool current() =>
        context.mounted &&
        db.profileId == profileId &&
        (route?.isCurrent ?? true);
    try {
      final result = await router.push<ValidatedSetupAccount>(
          television ? const TvAddServerRoute() : const AddServerRoute());
      if (result == null) return null;
      final offerLibrarySignIn =
          ServerSettingsState(server: result.server).usesNerdVpnAccountSignIn &&
              !hasHistoryAccount(result.server);
      final Server? saved;
      try {
        saved = await cubit.saveServer(result.server,
            isRouteCurrent: current,
            setupDecision: result.mediaCompanionDecision,
            onSaved: offerLibrarySignIn
                ? (account) => _offerLibrarySignIn(
                    context, account, cubit.appCubit, current,
                    television: television)
                : null);
      } catch (error) {
        if (context.mounted && (route?.isCurrent ?? true)) {
          handleError(context, error);
        }
        return null;
      }
      // The first instance activates Home and retires Welcome. Its route can
      // still report isCurrent during the replacement animation.
      if (saved != null &&
          !(saved.inUse && offerLibrarySignIn) &&
          current() &&
          NerdVpnAccess.supports(saved)) {
        if (television) {
          await router.push(TvManageSingleServerRoute(server: saved));
        } else {
          await router.push(ManageSingleServerRoute(server: saved));
        }
        if (current()) await cubit.refreshServers();
      }
      return saved;
    } finally {
      if (providedCubit == null) await cubit.close();
    }
  }

  static Future<void> validateAndClose(BuildContext context) async {
    final route = ModalRoute.of(context);
    // A popped form can remain mounted through its reverse transition.
    bool isCurrentRoute() => route?.isCurrent ?? true;

    try {
      Set<String>? decision;
      final server = await context.read<AddServerCubit>().validateServer(
          onMediaCompanionDecision: (value) => decision = value,
          isRouteCurrent: () => context.mounted && isCurrentRoute(),
          chooseMediaCompanions: (server, origins) async =>
              context.mounted && isCurrentRoute()
                  ? chooseSetupMediaCompanions(context, server, origins)
                  : null,
          prepareFirstInstance: () =>
              _prepareAiSListSetup(context, isCurrentRoute));
      if (server == null) return;
      var handedOff = false;
      try {
        if (context.mounted && isCurrentRoute()) {
          handedOff = await AutoRouter.of(context)
              .maybePop<ValidatedSetupAccount>(
                  (server: server, mediaCompanionDecision: decision));
        }
      } finally {
        if (!handedOff) await service.discardUnsavedSetupSession(server);
      }
    } catch (error) {
      if (context.mounted && isCurrentRoute()) handleError(context, error);
    }
  }

  static Future<SaveFirstInstancePreferences?> _prepareAiSListSetup(
      BuildContext context, bool Function() isRouteCurrent) async {
    if (!context.mounted || !isRouteCurrent()) return null;
    final filters = communityFilters;
    if (!filters.needsYoutubeSetup) return () async => true;
    final profile = filters.profileSelection;
    bool current() =>
        isRouteCurrent() &&
        identical(filters, communityFilters) &&
        profile == filters.profileSelection;
    final choices = await chooseAiSListSetup(context,
        block: filters.youtubeSetupAction(CommunityRule.youtubeBlock),
        warning: filters.youtubeSetupAction(CommunityRule.youtubeWarn));
    if (choices == null || !context.mounted || !current()) return null;
    return () async {
      if (!context.mounted || !current()) return false;
      try {
        await filters.completeYoutubeSetup(
            block: choices.block, warning: choices.warning);
        return context.mounted && current();
      } catch (_) {
        if (context.mounted && current()) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content:
                Text(AppLocalizations.of(context)!.communitySettingsFailed),
          ));
        }
        return false;
      }
    };
  }

  static void handleError(BuildContext context, dynamic e) {
    var locals = AppLocalizations.of(context)!;
    const wikiUrl =
        'https://github.com/lamarios/clipious/wiki/Common-Issues#video-thumbnails-not-working';
    final advice = connectionAdvice(e, locals);
    final errorMessage = switch (e) {
      GatewaySignInFailed() => advice,
      WrongThumbnailUrl() when isTv => '${e.getLabel(locals)}\n\n$wikiUrl',
      CannotAddServerError() => e.getLabel(locals),
      NerdVpnApiKeyException() => e.message,
      _ => e.toString(),
    };
    final approvalPending = e is NerdVpnAccessRequired && e.state == 'waiting';
    List<Widget> actions = [
      if (e is WrongThumbnailUrl && !isTv)
        TextButton(
            onPressed: () {
              unawaited(openExternalLink(context, Uri.parse(wikiUrl)));
            },
            child: Text(locals.openWikiLink)),
      TextButton(
          onPressed: () => Navigator.of(context).pop(), child: Text(locals.ok))
    ];

    showAlertDialog(
        context,
        approvalPending ? locals.nerdVpnApprovalPending : locals.error,
        [
          Text(advice),
          if (!approvalPending && errorMessage != advice) ...[
            const Gap(12),
            Text(errorMessage, style: Theme.of(context).textTheme.bodySmall),
          ],
        ],
        actions: actions);
  }

  @override
  Widget build(BuildContext context) {
    var locals = AppLocalizations.of(context)!;

    final device = getDeviceType();
    return Scaffold(
      appBar: AppBar(
        title: Text(locals.addServer),
        actions: [
          IconButton(
            tooltip: locals.profiles,
            icon: const Icon(Icons.account_circle_outlined),
            onPressed: () => showProfilePicker(context),
          ),
          IconButton(
            tooltip: locals.networkProxy,
            icon: const Icon(Icons.vpn_lock_outlined),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => const NetworkProxySettingsScreen())),
          ),
        ],
      ),
      body: SafeArea(
        bottom: false,
        child: ConditionalWrap(
          wrapIf: device == DeviceType.tablet,
          wrapper: (child) => Align(
            alignment: Alignment.topCenter,
            child: Container(
                constraints: const BoxConstraints(maxWidth: 500), child: child),
          ),
          child: BlocProvider(
            create: (BuildContext context) =>
                AddServerCubit(const AddServerState()),
            child: BlocBuilder<AddServerCubit, AddServerState>(
                builder: (context, state) {
              final cubit = context.read<AddServerCubit>();
              return Padding(
                padding: const EdgeInsets.all(8.0),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      ValueListenableBuilder(
                        valueListenable: cubit.urlController,
                        builder: (context, _, __) => Text(cubit.usesNerdVpnOnion
                            ? locals.nerdVpnOnionSetup
                            : cubit.usesNerdVpn
                                ? locals.nerdVpnAccessSignIn
                                : locals.instanceAddressDescription),
                      ),
                      const Gap(12),
                      const PublicInstancesButton(
                          openDirectory: openInstanceDirectory),
                      TextField(
                        controller: cubit.urlController,
                        keyboardType: TextInputType.url,
                        readOnly: state.loading,
                        decoration: InputDecoration(
                          labelText: locals.instanceAddress,
                          hintText: 'https://invidious.example',
                          helperText: locals.instanceAddressHelp,
                          helperMaxLines: 2,
                          errorText: cubit.urlController.text != 'https://' &&
                                  !state.valid
                              ? locals.instanceAddressError
                              : null,
                          errorMaxLines: 2,
                        ),
                        autocorrect: false,
                        enableSuggestions: false,
                        enableIMEPersonalizedLearning: false,
                      ),
                      ValueListenableBuilder(
                        valueListenable: cubit.urlController,
                        builder: (context, _, __) => cubit.usesNerdVpn
                            ? const SizedBox.shrink()
                            : Column(children: [
                                const Gap(10),
                                TextField(
                                  controller: cubit.nameController,
                                  readOnly: state.loading,
                                  maxLength: 80,
                                  decoration: InputDecoration(
                                      labelText: locals.accountName),
                                ),
                              ]),
                      ),
                      AddServerOptions(
                        state: state,
                        onSubmit: () => validateAndClose(context),
                      ),
                    ],
                  ),
                ),
              );
            }),
          ),
        ),
      ),
    );
  }
}
