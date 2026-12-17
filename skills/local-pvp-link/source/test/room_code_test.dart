import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:one_blade/net/net_route.dart';
import 'package:one_blade/net/room_code.dart';

void main() {
  InternetAddress ip(String s) => InternetAddress(s);

  test('code is the low 16 bits of the IPv4 address, five digits', () {
    expect(roomCodeOf(ip('192.168.9.183')), '02487');
    expect(roomCodeOf(ip('10.0.0.5')), '00005');
    expect(roomCodeOf(ip('172.20.255.255')), '65535');
    expect(roomCodeOf(ip('::1')), isNull);
  });

  test('code joins the high 16 bits of my own address', () {
    expect(hostOfCode('02487', ip('192.168.200.1')), ip('192.168.9.183'));
    expect(hostOfCode('00005', ip('10.0.7.9')), ip('10.0.0.5'));
  });

  test('bad codes give null', () {
    final me = ip('192.168.1.2');
    expect(hostOfCode('65536', me), isNull);
    expect(hostOfCode('123', me), isNull);
    expect(hostOfCode('123456', me), isNull);
    expect(hostOfCode('12a45', me), isNull);
    expect(hostOfCode('', me), isNull);
    expect(hostOfCode('00001', ip('::1')), isNull);
  });

  test('wifi address picks the real IPv4 of the Wi-Fi interface', () {
    final ifs = [
      ('lo0', [ip('127.0.0.1')]),
      ('utun3', [ip('10.8.0.2')]),
      ('en0', [ip('169.254.3.4'), ip('192.168.9.183')]),
    ];
    expect(wifiAddressOf(ifs, TargetPlatform.iOS), ip('192.168.9.183'));
    expect(wifiAddressOf([('pdp_ip0', [ip('10.1.2.3')])], TargetPlatform.iOS), isNull);
  });
}
