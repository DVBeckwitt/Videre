import 'package:clipious/utils/pretty_bytes.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('decimal size and speed labels use exact and rounded boundaries', () {
    expect(prettyBytes(999), '999 B');
    expect(prettyBytes(1000), '1 KB');
    expect(prettyBytes(1000000, locale: 'de'), '1 MB');
    expect(prettyBytes(1000000000, bits: true), '1 Gbit');
    expect(prettyBytes(999500), '1 MB');
    expect(prettyBytes(1250000, locale: 'de'), '1,25 MB');
    expect(prettyBytes(1000000, binary: false), '1 MB');
  });

  test('binary cache sizes and signed labels keep their units', () {
    expect(prettyBytes(1023, binary: true), '1020 B');
    expect(prettyBytes(1024, binary: true), '1 KiB');
    expect(prettyBytes(134217728, binary: true), '128 MiB');
    expect(prettyBytes(1536, binary: true, bits: true), '1.5 Kibit');
    expect(prettyBytes(-1250, signed: true), '-1.25 KB');
    expect(prettyBytes(1250, signed: true), '+1.25 KB');
    expect(prettyBytes(0, signed: true), ' 0 B');
    expect(prettyBytes(0.125), '0.125 B');
  });

  test('precision bounds are independent and do not leak to other labels', () {
    expect(prettyBytes(2120, locale: 'de', maximumFractionDigits: 1), '2,1 KB');
    expect(
        prettyBytes(2100, locale: 'de', minimumFractionDigits: 3), '2,100 KB');
    expect(prettyBytes(2120, locale: 'de'), '2,12 KB');
    expect(prettyBytes(2120, maximumFractionDigits: 1), '2.1 KB');
    expect(prettyBytes(2120, locale: 'en'), '2.12 KB');
  });
}
