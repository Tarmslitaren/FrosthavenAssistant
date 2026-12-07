import 'dart:ui' show Locale;

const int _kScriptCodeLength = 4;

/// Parses a stored locale setting such as 'en' or 'zh_Hant'.
///
/// A four letter second part is a script code, anything else a country code.
Locale parseLocale(String code) {
  final parts = code.split('_');
  if (parts.length != 2) {
    return Locale(parts.first);
  }
  return parts.last.length == _kScriptCodeLength
      ? Locale.fromSubtags(languageCode: parts.first, scriptCode: parts.last)
      : Locale(parts.first, parts.last);
}
