import 'dart:ui' show Locale;

import '../../l10n/app_localizations.dart';
import '../../Resource/locale_utils.dart';
import '../../Resource/settings.dart';
import '../../services/service_locator.dart';

AppLocalizations get commandL10n {
  try {
    final code = getIt<Settings>().locale.value;
    return lookupAppLocalizations(parseLocale(code));
  } catch (_) {
    return lookupAppLocalizations(const Locale('en'));
  }
}
