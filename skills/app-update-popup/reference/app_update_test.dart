// ĐỔI: tên package, bundle id, widget gốc của app (MyApp), chữ tiêu đề popup.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:CHANGE_ME/app.dart';
import 'package:CHANGE_ME/core/update/app_update.dart';
import 'package:CHANGE_ME/core/update/update_dialog.dart';

String _lookup(String version, [String? notes]) => jsonEncode({
      'resultCount': 1,
      'results': [
        {'version': version, 'releaseNotes': ?notes},
      ],
    });

class _Rig {
  _Rig(this.prefs);
  final SharedPreferences prefs;
  var now = DateTime(2026, 12, 18, 9);
  var language = 'vi';
  String? installed = '1.0.1';
  String body = _lookup('1.1.0', '• A');
  Object? error;
  final asked = <Uri>[];

  AppUpdateService service() => AppUpdateService(
        prefs: prefs,
        installedVersion: () async => installed,
        fetch: (url) async {
          asked.add(url);
          if (error != null) throw error!;
          return body;
        },
        language: () => language,
        country: 'vn',
        now: () => now,
      );
}

void main() {
  late _Rig rig;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    rig = _Rig(await SharedPreferences.getInstance());
  });

  test('so phiên bản từng số; thiếu số tính là 0', () {
    expect(compareVersions('1.10.0', '1.9.0'), greaterThan(0));
    expect(compareVersions('1.0.1', '1.1.0'), lessThan(0));
    expect(compareVersions('1.3', '1.3.0'), 0);
  });

  test('đọc câu trả lời tra cứu; rỗng hoặc rác thì không có gì', () {
    final r = parseLookup(_lookup('1.1.0', '• A'))!;
    expect((r.version, r.notes), ('1.1.0', '• A'));
    expect(parseLookup(_lookup('1.1.0'))!.notes, '');
    expect(parseLookup('{"resultCount":0,"results":[]}'), isNull);
    expect(parseLookup('not json'), isNull);
  });

  test('địa chỉ tra cứu: bundle của app, "Có gì mới" tiếng Việt chỉ khi giao diện tiếng Việt', () {
    final vi = lookupUrl(country: 'vn', language: 'vi');
    expect(vi.host, 'itunes.apple.com');
    expect(vi.queryParameters['bundleId'], 'com.example.CHANGE_ME');
    expect(vi.queryParameters['lang'], 'vi_vn');
    expect(lookupUrl(country: 'jp', language: 'en').queryParameters['lang'], 'en_us');
  });

  test('bản mới hơn được báo đúng một lần, kể cả sau khi mở lại app', () async {
    final s = rig.service();
    await s.start();
    expect(s.available?.version, '1.1.0');
    expect(s.shouldAnnounce, isTrue);
    await s.markShown();
    expect(s.shouldAnnounce, isFalse);
    final again = rig.service();
    await again.start();
    expect(again.shouldAnnounce, isFalse);
    expect(again.available?.version, '1.1.0');
  });

  test('hỏi Apple tối đa 6 tiếng một lần; mỗi lần một địa chỉ khác (vượt bộ nhớ đệm của Apple)', () async {
    await rig.service().start();
    rig.now = rig.now.add(const Duration(hours: 2));
    await rig.service().start();
    expect(rig.asked, hasLength(1));
    rig.now = rig.now.add(const Duration(hours: 4));
    await rig.service().start();
    expect(rig.asked, hasLength(2));
    expect(rig.asked.first, isNot(rig.asked.last));
  });

  test('lỗi mạng: im lặng, giữ câu trả lời cũ, lần mở sau hỏi lại ngay', () async {
    await rig.service().start();
    rig.now = rig.now.add(const Duration(days: 2));
    rig.error = const SocketException('offline');
    final s = rig.service();
    await s.start();
    expect(s.available?.version, '1.1.0');
    rig.now = rig.now.add(const Duration(minutes: 5));
    rig.error = null;
    await rig.service().start();
    expect(rig.asked, hasLength(3));
  });

  test('đổi ngôn ngữ giao diện thì hỏi lại ngay để "Có gì mới" theo ngôn ngữ', () async {
    await rig.service().start();
    rig.now = rig.now.add(const Duration(hours: 1));
    rig.language = 'en';
    rig.body = _lookup('1.1.0', '• English');
    final s = rig.service();
    await s.start();
    expect(rig.asked.last.queryParameters['lang'], 'en_us');
    expect(s.available?.notes, '• English');
  });

  test('bản bằng hoặc cũ hơn không báo; không biết bản đang cài (ngoài iOS) thì không hỏi', () async {
    rig.body = _lookup('1.0.1');
    final same = rig.service();
    await same.start();
    expect(same.available, isNull);
    rig.installed = null;
    rig.now = rig.now.add(const Duration(days: 1));
    final off = rig.service();
    await off.start();
    expect(rig.asked, hasLength(1));
    expect(off.available, isNull);
  });

  group('UpdateAnnouncer', () {
    Future<int> pumpApp(WidgetTester tester, AppUpdateService s, {Widget? over}) async {
      var opened = 0;
      await tester.pumpWidget(MyApp(
        localeCode: ValueNotifier('en'),
        home: UpdateAnnouncer(
          service: s,
          delay: const Duration(seconds: 1),
          openStore: () async => opened++,
          child: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => over ?? const SizedBox())),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ));
      return opened;
    }

    testWidgets('màn chính: hiện hộp báo với "Có gì mới"; Cập nhật mở App Store; lần sau không hiện lại', (tester) async {
      final s = rig.service();
      var opened = 0;
      await tester.pumpWidget(MyApp(
        localeCode: ValueNotifier('en'),
        home: UpdateAnnouncer(
          service: s,
          delay: const Duration(seconds: 1),
          openStore: () async => opened++,
          child: const Scaffold(body: SizedBox()),
        ),
      ));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(seconds: 1));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();
      expect(find.text('<App> 1.1.0 is out'), findsOneWidget);
      expect(find.text('• A'), findsOneWidget);
      await tester.tap(find.text('Update'));
      await tester.pumpAndSettle();
      expect(opened, 1);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      expect(s.shouldAnnounce, isFalse);
    });

    testWidgets('đang mở màn khác chồng lên: không chen hộp, để lần sau', (tester) async {
      final s = rig.service();
      await pumpApp(tester, s);
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 1));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();
      expect(find.byType(UpdateDialog), findsNothing);
      expect(s.shouldAnnounce, isTrue);
    });
  });
}
