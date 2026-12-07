import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:frosthaven_assistant/Resource/locale_utils.dart';
import 'package:frosthaven_assistant/l10n/app_localizations.dart';

void main() {
  test('parses a language code', () {
    expect(parseLocale('de'), const Locale('de'));
  });

  test('parses a country code', () {
    expect(parseLocale('en_US'), const Locale('en', 'US'));
  });

  test('parses a script code', () {
    expect(parseLocale('zh_Hant').scriptCode, 'Hant');
    expect(parseLocale('zh_Hant').countryCode, isNull);
  });

  test('zh_Hant resolves to Traditional Chinese', () {
    expect(lookupAppLocalizations(parseLocale('zh_Hant')).localeName, 'zh_Hant');
    expect(lookupAppLocalizations(parseLocale('zh')).localeName, 'zh');
  });
}
