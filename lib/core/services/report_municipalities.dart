import '../constants/gaza_municipalities.dart';

/// Display names and legacy ID aliases from records visible to this report.
class ReportMunicipalities {
  final Map<String, String> _byId = {};
  final Set<String> _ambiguous = {};

  static final _spaces = RegExp(r'\s+');
  static final _prefix = RegExp(r'^بلدي[ةه]\s+');
  static final _opaque = RegExp(r'^[A-Za-z0-9_-]{20,}$');
  static final _catalog = {
    for (final city in gazaMunicipalities) ...{
      city.nameAr: 'بلدية ${city.nameAr}',
      city.nameEn.toLowerCase(): 'بلدية ${city.nameAr}',
    },
  };

  static String _text(dynamic value) =>
      (value is String ? value : '').trim().replaceAll(_spaces, ' ');

  static String? _catalogName(String value) =>
      _catalog[value.replaceFirst(_prefix, '').toLowerCase()];

  static String? _name(dynamic raw) {
    final value = _text(raw);
    if (value.isEmpty || const {'all', 'assigned_only', 'smoke municipality',
        'غير محددة', 'null', 'unknown'}.contains(value.toLowerCase()) ||
        _opaque.hasMatch(value)) return null;
    return _catalogName(value) ?? value;
  }

  String? _explicit(Map<String, dynamic> row) {
    final id = _text(row['municipalityId']);
    for (final raw in [row['municipalityName'], row['municipality'],
      if (row['_entity'] == 'municipality') row['name']]) {
      if (id.isNotEmpty && _text(raw) == id && _catalogName(id) == null) continue;
      final name = _name(raw);
      if (name != null) return name;
    }
    return null;
  }

  void register(Map<String, dynamic> row, {String? coordinatorId}) {
    final name = _explicit(row) ?? (coordinatorId == null ? null : _catalogName(_text(row['scope'])));
    if (name == null) return;
    for (final raw in [row['municipalityId'], coordinatorId,
      if (row['_entity'] == 'municipality') row['id']]) {
      final id = _text(raw);
      if (id.isEmpty || id == 'all' || id == 'assigned_only' || _ambiguous.contains(id)) continue;
      if (_byId.containsKey(id) && _byId[id] != name) {
        _byId.remove(id);
        _ambiguous.add(id);
      } else {
        _byId[id] = name;
      }
    }
  }

  String? label(Map<String, dynamic> row, {bool profile = false}) {
    final id = _text(row['municipalityId']);
    return _explicit(row) ?? _byId[id] ?? _byId[_text(row['municipality'])] ??
        _catalogName(id) ?? (profile ? _catalogName(_text(row['scope'])) : null);
  }

  bool matches(Map<String, dynamic> row, String? selected, {bool profile = false}) {
    if (selected == null || selected.isEmpty || _text(row['municipalityId']) == selected) return true;
    final name = label(row, profile: profile);
    return name != null && name == (_byId[selected] ?? _name(selected));
  }
}
