import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

/// Báo bản mới trên App Store (skill app-update-popup).
/// ĐỔI: [appBundleId], [appStoreUrl] (Apple ID số trên App Store Connect), tên hàm mở cửa hàng nếu muốn.
/// Hỏi trang tra cứu công khai của Apple theo bundle id, không cần server riêng.
const appBundleId = 'com.example.CHANGE_ME';

/// Apple ID (số) của app trên App Store Connect: trang App Store của app.
final appStoreUrl = Uri.parse('https://apps.apple.com/app/idCHANGE_ME');

/// Âm khi [a] cũ hơn [b], 0 khi bằng, dương khi mới hơn. So từng số; thiếu hoặc không phải số tính là 0,
/// nên `1.3` bằng `1.3.0` và `1.10.0` mới hơn `1.9.0`.
int compareVersions(String a, String b) {
  List<int> parts(String v) => v.trim().split('.').map((p) => int.tryParse(p) ?? 0).toList();
  final x = parts(a);
  final y = parts(b);
  for (var i = 0; i < x.length || i < y.length; i++) {
    final d = (i < x.length ? x[i] : 0) - (i < y.length ? y[i] : 0);
    if (d != 0) return d;
  }
  return 0;
}

/// Bản đang bán trên App Store và mục "Có gì mới".
@immutable
class StoreRelease {
  const StoreRelease(this.version, this.notes);
  final String version;
  final String notes;
}

/// Bản trong câu trả lời tra cứu; null khi app không có ở cửa hàng nước đó hoặc câu trả lời lạ.
StoreRelease? parseLookup(String body) {
  try {
    final json = jsonDecode(body);
    if (json is! Map) return null;
    final results = json['results'];
    if (results is! List || results.isEmpty) return null;
    final first = results.first;
    if (first is! Map) return null;
    final version = first['version'];
    if (version is! String || version.trim().isEmpty) return null;
    final notes = first['releaseNotes'];
    return StoreRelease(version.trim(), notes is String ? notes.trim() : '');
  } on FormatException {
    return null;
  }
}

/// Địa chỉ tra cứu ở cửa hàng [country], mục "Có gì mới" theo ngôn ngữ giao diện (không có `lang` thì Apple trả
/// tiếng của cửa hàng, vd tiếng Nhật ở jp). [nonce] khác nhau mỗi lần: máy chủ Apple giữ câu trả lời của một địa chỉ
/// cả ngày sau khi phát hành (đã gặp 2026-12-17: country=vn&lang=vi_vn vẫn báo 1.2.1 khi cửa hàng đã bán 1.2.2).
Uri lookupUrl({required String country, required String language, int? nonce}) => Uri.https('itunes.apple.com', '/lookup', {
      'bundleId': appBundleId,
      'country': country,
      'lang': language == 'vi' ? 'vi_vn' : 'en_us',
      if (nonce != null) 't': '$nonce',
    });

/// GET đọc ra chữ UTF-8; quá 10 s là lỗi (lỗi thì im lặng, lần mở sau hỏi lại).
Future<String> httpFetchText(Uri url) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final req = await client.getUrl(url);
    final res = await req.close().timeout(const Duration(seconds: 10));
    if (res.statusCode != 200) throw HttpException('status ${res.statusCode}', uri: url);
    return await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 10));
  } finally {
    client.close(force: true);
  }
}

/// Bản đang chạy; null ngoài iOS (Android chưa phát hành, không báo).
Future<String?> installedIosVersion() async {
  if (!Platform.isIOS) return null;
  return (await PackageInfo.fromPlatform()).version;
}

/// Mở trang app trong app App Store.
Future<void> openAppStorePage() async {
  await launchUrl(appStoreUrl, mode: LaunchMode.externalApplication);
}

/// Biết khi App Store bán bản app mới hơn bản đang cài. Hỏi Apple tối đa mỗi [checkEvery] (sớm hơn khi đổi
/// ngôn ngữ giao diện, để "Có gì mới" theo ngôn ngữ, hoặc khi lần trước lỗi); câu trả lời và bản đã báo lưu ở
/// [prefs]. Lỗi thì im lặng.
class AppUpdateService extends ChangeNotifier {
  AppUpdateService({
    required this.prefs,
    required this.installedVersion,
    required this.fetch,
    required this.language,
    this.country,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// Bản dùng chung cả app (như `Ads.instance`); null = không kiểm tra (demo, test).
  static AppUpdateService? instance;

  static const checkEvery = Duration(hours: 6);
  static const prefsKey = 'appUpdate.v1';

  final SharedPreferences prefs;
  final Future<String?> Function() installedVersion;
  final Future<String> Function(Uri url) fetch;
  final String Function() language;
  /// Cửa hàng nước nào (vd 'vn'); null = theo vùng của máy.
  final String? country;
  final DateTime Function() _now;

  String? _installed;
  StoreRelease? _latest;
  String? _shown;
  DateTime? _checkedAt;
  String? _checkedLanguage;
  Future<void>? _starting;

  /// Bản đang chạy; null ngoài iOS.
  String? get installed => _installed;

  /// Bản trên cửa hàng khi mới hơn [installed].
  StoreRelease? get available {
    final i = _installed;
    final l = _latest;
    if (i == null || l == null) return null;
    return compareVersions(l.version, i) > 0 ? l : null;
  }

  /// Có bản mới chưa báo lần nào.
  bool get shouldAnnounce {
    final a = available;
    return a != null && a.version != _shown;
  }

  /// Đọc điều đã biết, rồi hỏi Apple nếu tới hạn. Gọi nhiều lần cùng lúc thì chung một lượt.
  Future<void> start() => _starting ??= _start().whenComplete(() => _starting = null);

  Future<void> _start() async {
    try {
      _installed = await installedVersion();
    } on Object {
      _installed = null;
    }
    _load();
    notifyListeners();
    if (_installed == null) return;
    final lang = language();
    final last = _checkedAt;
    final due = last == null || _now().difference(last) >= checkEvery || _checkedLanguage != lang;
    if (!due) return;
    try {
      final store = country ?? (PlatformDispatcher.instance.locale.countryCode ?? 'vn').toLowerCase();
      final release = parseLookup(await fetch(lookupUrl(country: store, language: lang, nonce: _now().millisecondsSinceEpoch)));
      if (release != null) _latest = release;
    } on Object {
      // Mất mạng hoặc Apple không trả lời: giữ câu trả lời cũ, lần mở sau hỏi lại.
      notifyListeners();
      return;
    }
    _checkedAt = _now();
    _checkedLanguage = lang;
    await _save();
    notifyListeners();
  }

  /// Đã báo bản [available] hiện tại.
  Future<void> markShown() async {
    final a = available;
    if (a == null) return;
    _shown = a.version;
    await _save();
    notifyListeners();
  }

  void _load() {
    try {
      final raw = prefs.getString(prefsKey);
      if (raw == null) return;
      final j = jsonDecode(raw);
      if (j is! Map) return;
      final version = j['version'];
      _latest = version is String ? StoreRelease(version, (j['notes'] as String?) ?? '') : null;
      _shown = j['shown'] as String?;
      _checkedAt = DateTime.tryParse((j['checkedAt'] as String?) ?? '');
      _checkedLanguage = j['language'] as String?;
    } on Object {
      // Dữ liệu hỏng coi như chưa có.
    }
  }

  Future<void> _save() async {
    try {
      await prefs.setString(
        prefsKey,
        jsonEncode({
          'checkedAt': _checkedAt?.toIso8601String(),
          'language': _checkedLanguage,
          'version': _latest?.version,
          'notes': _latest?.notes,
          'shown': _shown,
        }),
      );
    } on Object {
      // Không lưu được: lần mở sau hỏi lại.
    }
  }
}
