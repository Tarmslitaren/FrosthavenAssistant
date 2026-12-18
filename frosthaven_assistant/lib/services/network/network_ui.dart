import 'dart:async';

import 'package:flutter/material.dart';
import 'package:frosthaven_assistant/Resource/settings.dart';
import 'package:frosthaven_assistant/services/network/client.dart';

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
    return _buildMessageToasts();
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

/// Shows a banner at the top of the game area for as long as the client is
/// reconnecting on its own after losing its host. The close button stops the
/// retries; the banner also goes away by itself when the reconnect succeeds
/// or finally gives up. Place it in a [Stack].
///
/// It is a plain widget driven by [Client.reconnecting], not a snackbar:
/// other code clears and queues snackbars (toasts, error messages), which
/// hid it, dropped it from the queue for good, or put toasts over its close
/// button.
class ReconnectBanner extends StatelessWidget {
  const ReconnectBanner({super.key, this.client});

  static const double _bannerFontSize = 22;

  // injected for testing
  final Client? client;

  @override
  Widget build(BuildContext context) {
    final Client client = this.client ?? getIt<Client>();
    return ValueListenableBuilder<bool>(
      valueListenable: client.reconnecting,
      builder: (context, reconnecting, _) {
        if (!reconnecting) return const SizedBox.shrink();
        final l10n = AppLocalizations.of(context)!;
        // At most two lines, with text scaling capped: a freely wrapping
        // banner at large text sizes covered the game area and pushed its
        // own close button off screen, while one line cut off
        // "Reconnecting…" on portrait phones.
        return MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.3,
          child: Positioned(
          top: 8,
          left: 8,
          right: 8,
          child: Center(
            child: Material(
              color: Colors.orange.shade800,
              elevation: 6,
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.only(left: 16, right: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white),
                    ),
                    const SizedBox(width: 12),
                    Flexible(
                        child: Text(l10n.reconnectingToServer,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: toastTextStyle.copyWith(
                                fontSize: _bannerFontSize,
                                color: Colors.white))),
                    IconButton(
                      icon: const Icon(Icons.close, color: Colors.white),
                      tooltip: l10n.cancelConnect,
                      iconSize: _bannerFontSize,
                      onPressed: client.stopReconnecting,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        );
      },
    );
  }
}
