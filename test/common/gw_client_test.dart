import 'package:fl_clash/common/gw_client.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('gw account data maps getuserinfo response', () {
    final account = GwAccountData.tryParse({
      'ret': 1,
      'info': {
        'subUrl': 'https://panel.example',
        'ssrSubToken': '/client/subscribe/token',
        'user': {
          'email': 'user@example.com',
          'class': 3,
          'class_expire': '2027-06-06 22:52:03',
          'transfer_enable': 1000,
          'u': 100,
          'd': 200,
        },
      },
    });
    expect(account, isNotNull);
    expect(
      account!.subscriptionUrl,
      'https://panel.example/client/subscribe/token?clash=1',
    );
    expect(account.info.total, 1000);
    expect(account.info.upload, 100);
    expect(account.info.download, 200);
    expect(account.info.expire, greaterThan(0));
    expect(account.email, 'user@example.com');
    expect(account.planName, 'VIP3');
  });

  test('gw account data accepts the response as json text', () {
    final account = GwAccountData.tryParse(
      '{"ret":1,"info":{"subUrl":"https://a","ssrSubToken":"/b","user":{"class":1}}}',
    );
    expect(account, isNotNull);
    expect(account!.subscriptionUrl, 'https://a/b?clash=1');
    expect(account.email, isNull);
    expect(account.info.total, 0);
  });

  test('gw account data rejects an unauthenticated payload', () {
    expect(GwAccountData.tryParse({'ret': -1}), isNull);
    expect(GwAccountData.tryParse('not json'), isNull);
  });
}
