import 'catalog.dart';

/// App-owned labels only. Message bodies, contact names, server responses and
/// file names are never used as translation keys. Substitute arguments once.
const languageNames = <String, String>{
  'ru': 'Русский',
  'en': 'English',
  'es': 'Español',
  'pt': 'Português (Brasil)',
  'fr': 'Français',
  'uz': 'O‘zbekcha',
  'be': 'Беларуская',
};

final _columns = {
  for (final entry in languageNames.keys.skip(1).indexed) entry.$2: entry.$1,
};
final _slot = RegExp(r'\{(\d+)\}');
String _language = 'ru';
String get uiLanguage => _language;
void setUiLanguage(String code) {
  _language = languageNames.containsKey(code) ? code : 'ru';
}

String uiText(String key, [List<Object?> args = const []]) {
  final column = _columns[_language];
  final text = column == null ? key : translations[key]?[column] ?? key;
  if (args.isEmpty) return text;
  return text.replaceAllMapped(_slot, (m) => args[int.parse(m[1]!)].toString());
}
