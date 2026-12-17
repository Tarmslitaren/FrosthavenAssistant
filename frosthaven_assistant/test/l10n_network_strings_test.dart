import 'package:flutter_test/flutter_test.dart';
import 'package:frosthaven_assistant/l10n/app_localizations.dart';

void main() {
  // The reconnect banner and its give-up message must exist in every
  // language the app ships, not just fall back to empty text.
  for (final locale in AppLocalizations.supportedLocales) {
    test('reconnect messages are translated for $locale', () {
      final l10n = lookupAppLocalizations(locale);
      expect(l10n.reconnectingToServer, isNotEmpty);
      expect(l10n.reconnectFailed, isNotEmpty);
    });

    test('undo banner messages name the action or count for $locale', () {
      final l10n = lookupAppLocalizations(locale);
      expect(l10n.undoNoticeUndone('Imbue fire'), contains('Imbue fire'));
      expect(l10n.undoNoticeRedone('Imbue fire'), contains('Imbue fire'));
      expect(l10n.undoNoticeUndoneMany(3), contains('3'));
      expect(l10n.undoNoticeRedoneMany(3), contains('3'));
    });
  }
}
