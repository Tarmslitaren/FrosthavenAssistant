import 'dart:async';

import 'package:flutter/material.dart';
import 'package:frosthaven_assistant/Resource/settings.dart';
import 'package:frosthaven_assistant/services/network/client.dart';

import '../../Resource/app_constants.dart';
import '../../Resource/ui_utils.dart';
import '../../l10n/app_localizations.dart';
import '../service_locator.dart';
import 'network.dart';

class NetworkUI extends StatelessWidget {
  const NetworkUI({super.key, this.network, this.settings, this.client});

  // injected for testing
  final Network? network;
  final Settings? settings;
  final Client? client;

  Network get _network => network ?? getIt<Network>();
  Settings get _settings => settings ?? getIt<Settings>();
  Client get _client => client ?? getIt<Client>();

  @override
  Widget build(BuildContext context) {
    return _ReconnectBanner(
      client: _client,
      child: _buildMessageToasts(),
    );
  }

  Widget _buildMessageToasts() {
    //dummy ui to get context to make toasts.
    return ValueListenableBuilder<String>(
        valueListenable: _network.networkMessage,
        builder: (context, value, child) {
          Future.delayed(const Duration(milliseconds: 200), () {
            String message = _network.networkMessage.value;
            if (message != "") {
              if (context.mounted && _network.networkMessageIsError.value) {
                showErrorToastStickyWithRetry(
                    context, _network.networkMessage.value, () {
                  if (_settings.client.value != ClientState.connected &&
                      _settings.lastKnownConnection != "") {
                    _settings.client.value = ClientState.connecting;
                    unawaited(_client.connect(_settings.lastKnownConnection));
                    _settings.saveToDisk();
                  }
                });
              } else {
                if (context.mounted) {
                  showToast(context, _network.networkMessage.value);
                }
              }
              _network.networkMessageIsError.value = false;
              _network.networkMessage.value = "";
            }
          });

          return const SizedBox(
            //todo: remove hack?
            width: 0.00001,
            height: 0.00001,
          );
        });
  }
}

/// Shows a banner for as long as the client is reconnecting on its own after
/// losing its host. The close button stops the retries; the banner also goes
/// away by itself when the reconnect succeeds or finally gives up.
class _ReconnectBanner extends StatefulWidget {
  const _ReconnectBanner({required this.client, required this.child});

  final Client client;
  final Widget child;

  @override
  State<_ReconnectBanner> createState() => _ReconnectBannerState();
}

class _ReconnectBannerState extends State<_ReconnectBanner> {
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _banner;
  // False while the banner waits behind another toast. A queued snackbar
  // can't be closed, so it closes itself on appearing if no longer needed.
  bool _bannerShowing = false;

  @override
  void initState() {
    super.initState();
    widget.client.reconnecting.addListener(_update);
    if (widget.client.isReconnecting) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _update());
    }
  }

  @override
  void dispose() {
    widget.client.reconnecting.removeListener(_update);
    super.dispose();
  }

  void _update() {
    if (!mounted) return;
    if (widget.client.isReconnecting) {
      _show();
    } else if (_bannerShowing) {
      _banner?.close();
    }
  }

  void _show() {
    if (_banner != null) return;
    final messenger = ScaffoldMessenger.of(context);
    final l10n = AppLocalizations.of(context)!;
    // Queued, not shown over a toast already up: clearing it would dismiss
    // e.g. a scenario rule note for good. The banner follows once it closes.
    late final ScaffoldFeatureController<SnackBar, SnackBarClosedReason>
        banner;
    banner = messenger.showSnackBar(SnackBar(
      onVisible: () {
        _bannerShowing = true;
        if (!widget.client.isReconnecting) banner.close(); // done meanwhile
      },
      duration: const Duration(days: 1),
      // Only the close button stops reconnecting, not a stray swipe.
      dismissDirection: DismissDirection.none,
      backgroundColor: Colors.orange.shade800,
      content: Row(
        children: [
          const SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(
                strokeWidth: 2, color: Colors.white),
          ),
          const SizedBox(width: 12),
          Expanded(
              child: Text(l10n.reconnectingToServer, style: toastTextStyle)),
          IconButton(
            icon: const Icon(Icons.close, color: Colors.white),
            tooltip: l10n.cancelConnect,
            iconSize: kFontSizeToast,
            onPressed: widget.client.stopReconnecting,
          ),
        ],
      ),
    ));
    _banner = banner;
    banner.closed.then((_) {
      if (!identical(_banner, banner)) return;
      _banner = null;
      _bannerShowing = false;
      // Other code clears every snackbar (the toast notifier on a rebuild,
      // e.g. on resume, or an error toast). If retries are still running,
      // put the banner, and its close button, straight back.
      if (mounted && widget.client.isReconnecting) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _update());
      }
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
