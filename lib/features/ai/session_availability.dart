import 'dart:convert';

class SessionAvailability {
  final _slots = <String, List<String>>{};
  ({String from, String to})? lastRange;
  bool get queried => _slots.isNotEmpty;
  void observe(String observation) {
    final raw = jsonDecode(observation);
    if (raw is! Map || raw.containsKey('error') || raw.isEmpty) return;
    final days = raw.keys.cast<String>().toList()..sort();
    final first = DateTime.tryParse('${days.first}T00:00:00Z');
    if (first == null || days.length > 31) return;
    for (final (i, day) in days.indexed) {
      if (raw[day] is! List ||
          first.add(Duration(days: i)).toIso8601String().split('T').first !=
              day) {
        return;
      }
    }
    lastRange = (from: days.first, to: days.last);
    for (final entry in raw.entries) {
      if (entry.value is List) {
        _slots[entry.key] = (entry.value as List).whereType<String>().toList();
      }
    }
  }
}
