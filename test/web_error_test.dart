import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/ui/browser/web_error.dart';

void main() {
  test('Chromium error descriptions map to what the user can act on', () {
    WebErrorKind kind(String d) => WebError.fromDescription(d).kind;
    expect(kind('net::ERR_INTERNET_DISCONNECTED'), WebErrorKind.offline);
    expect(kind('net::ERR_NAME_NOT_RESOLVED'), WebErrorKind.notFound);
    expect(kind('net::ERR_CONNECTION_TIMED_OUT'), WebErrorKind.timeout);
    expect(kind('net::ERR_CERT_DATE_INVALID'), WebErrorKind.insecure);
    expect(kind('net::ERR_TOO_MANY_REDIRECTS'), WebErrorKind.other);
  });

  test('the code is kept verbatim for reporting', () {
    expect(
      WebError.fromDescription('net::ERR_TOO_MANY_REDIRECTS').code,
      'ERR_TOO_MANY_REDIRECTS',
    );
    expect(WebError.fromDescription('something odd').code, 'something odd');
  });
}
