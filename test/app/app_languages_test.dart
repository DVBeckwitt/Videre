import 'dart:ui';

import 'package:clipious/l10n/app_languages.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('device language preferences preserve a supported script with a region',
      () {
    const deviceLocale = Locale.fromSubtags(
        languageCode: 'zh', scriptCode: 'Hant', countryCode: 'TW');
    const traditionalChinese =
        Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant');

    expect(resolveDeviceAppLocale([const Locale('zz'), deviceLocale]),
        traditionalChinese);
    expect(resolveDeviceAppLocale([const Locale('fr', 'CA'), deviceLocale]),
        const Locale('fr'));
    expect(resolveDeviceAppLocale(null), const Locale('en'));
  });
}
