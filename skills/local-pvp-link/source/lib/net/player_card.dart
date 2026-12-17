// lib/net/player_card.dart
import '../app/progress.dart';
import '../game/attributes.dart';
import '../game/brush.dart' show BandSway;
import '../game/fighter.dart' show kPlayerStats;
import '../game/gear.dart' show Slot, kAttachments, kGear, kNewGameGear;
import '../game/gear_draw.dart' show GearLook;
import '../game/versus.dart';

/// Giới hạn khi nhận thẻ từ dây: máu tối đa, cấp rèn, số ô phụ kiện mỗi món, độ dài tên (ký tự).
const kCardMaxHp = 500.0, kCardMaxForge = 20, kCardMaxSockets = 4, kCardNameMax = 32;

/// Thẻ trang bị gửi qua mạng (spec giao hữu, mục 3.5): tên nhân vật, gia huy, kiếm đang cầm (id và tên); đồ đang mặc
/// theo ô (tên `Slot`, '' là ô trống), cấp rèn, phụ kiện gắn; quyền phổ đã luyện thành; thuộc tính đã cộng sẵn (tên
/// `Attr`) và máu tối đa. Máy nhận vẽ thẻ bằng code có sẵn (người que mặc thử, radar) và dựng người đấu từ thẻ.
class PlayerCard {
  const PlayerCard({
    required this.name,
    required this.crest,
    required this.sword,
    required this.blade,
    required this.equipped,
    this.forge = const {},
    this.sockets = const {},
    this.mastered = const [],
    required this.attrs,
    required this.maxHp,
  });

  final String name, crest, sword, blade;
  final Map<String, String> equipped;
  final Map<String, int> forge;
  final Map<String, List<String?>> sockets;
  final List<String> mastered;
  final Map<String, int> attrs;
  final double maxHp;

  factory PlayerCard.of(Progress p) {
    final eq = p.equipped, at = p.attrs();
    return PlayerCard(
      name: p.heroName,
      crest: p.crest,
      sword: p.sword.id,
      blade: p.bladeName(p.sword.id),
      equipped: {for (final MapEntry(:key, :value) in eq.entries) key.name: value},
      forge: {
        for (final id in eq.values)
          if (id.isNotEmpty && p.forgeLevel(id) > 0) id: p.forgeLevel(id),
      },
      sockets: {
        for (final id in eq.values)
          if (id.isNotEmpty && p.socketsOf(id).any((a) => a != null)) id: p.socketsOf(id),
      },
      mastered: p.masteredMoves.toList()..sort(),
      attrs: {
        for (final a in Attr.values)
          if (at[a] != 0) a.name: at[a],
      },
      maxHp: applyAttrs(kPlayerStats, at).maxHp,
    );
  }

  /// Thuộc tính đã cộng sẵn của người này.
  AttrSet get attrSet => AttrSet({
        for (final a in Attr.values)
          if ((attrs[a.name] ?? 0) != 0) a: attrs[a.name]!,
      });

  /// Đồ để vẽ người que mặc thử hay người đấu.
  GearLook look({BandSway? sway}) => GearLook(
        head: equipped['head'] ?? '',
        body: equipped['body'] ?? '',
        sword: sword,
        legs: equipped['legs'],
        feet: equipped['feet'],
        hands: equipped['hands'],
        sockets: sockets,
        sway: sway,
      );

  /// Một bên trận giao hữu: chỉ số như trận thường (`applyAttrs(kPlayerStats, ...)`), mẫu đầu [head].
  VersusSide side({required int head}) => VersusSide(
        name: name,
        crest: crest,
        sword: sword,
        blade: blade,
        stats: applyAttrs(kPlayerStats, attrSet),
        gear: look(sway: BandSway()),
        mastered: mastered.toSet(),
        head: head,
      );

  Map<String, Object?> toJson() => {
        'name': name,
        'crest': crest,
        'sword': sword,
        'blade': blade,
        'equipped': equipped,
        'forge': forge,
        'sockets': sockets,
        'mastered': mastered,
        'attrs': attrs,
        'maxHp': maxHp,
      };

  /// Dựng thẻ từ dữ liệu nhận qua dây: mọi bản đồ dựng eager (sai kiểu thì ném ngay trong đường `try`), id lạ bị bỏ
  /// (ô thiếu là ô trống, kiếm lạ thành kiếm mặc định), thuộc tính kẹp trong [kAttrMin], [kAttrMax], máu trong
  /// [1, [kCardMaxHp]].
  factory PlayerCard.fromJson(Map<String, Object?> j) {
    String cut(String s, int n) => String.fromCharCodes(s.runes.take(n));
    final rawEq = j['equipped']! as Map;
    // ô thiếu hay id lạ thì trống (người chơi mới chỉ cầm kiếm tre), kiếm thiếu thì kiếm tre
    final eq = <String, String>{
      for (final e in kNewGameGear.entries) e.key.name: e.value,
    };
    for (final e in rawEq.entries) {
      final slot = Slot.values.where((s) => s.name == e.key as String).firstOrNull;
      final id = e.value as String;
      final g = kGear[id];
      if (slot != null && g != null && g.slot == slot) eq[slot.name] = id;
    }
    final sword = eq['sword']!;
    final worn = eq.values.toSet();
    final forge = <String, int>{};
    for (final e in (j['forge'] as Map? ?? const {}).entries) {
      final id = e.key as String, lv = e.value as int;
      if (worn.contains(id) && lv > 0) forge[id] = lv.clamp(0, kCardMaxForge);
    }
    final sockets = <String, List<String?>>{};
    for (final e in (j['sockets'] as Map? ?? const {}).entries) {
      final id = e.key as String;
      final list = [for (final a in e.value as List) a as String?];
      if (!worn.contains(id)) continue;
      sockets[id] = [for (final a in list.take(kCardMaxSockets)) a != null && kAttachments.containsKey(a) ? a : null];
    }
    final attrs = <String, int>{};
    for (final e in (j['attrs'] as Map? ?? const {}).entries) {
      final k = e.key as String, v = e.value as int;
      if (Attr.values.any((a) => a.name == k)) attrs[k] = v.clamp(kAttrMin, kAttrMax);
    }
    return PlayerCard(
      name: cut(j['name']! as String, kCardNameMax),
      crest: j['crest']! as String,
      sword: sword,
      blade: cut(j['blade']! as String, kCardNameMax),
      equipped: eq,
      forge: forge,
      sockets: sockets,
      mastered: [for (final m in j['mastered'] as List? ?? const []) m as String],
      attrs: attrs,
      maxHp: ((j['maxHp']! as num).toDouble()).clamp(1.0, kCardMaxHp),
    );
  }
}
