/// Hermes pet DTOs from the Gateway `pet.*` JSON-RPC family.
///
/// These mirror `tui_gateway/contracts/projects_pets.py` and
/// `tui_gateway/server.py::_pet_sprite_payload` so Android renders the same
/// petdex spritesheet Hermes Desktop renders. Every field is treated as
/// untrusted gateway data: malformed payloads degrade to a disabled/incomplete
/// pet instead of throwing into a page build.
library;

import 'dart:convert';
import 'dart:typed_data';

/// The seven animation states Hermes maps agent activity onto.
///
/// Row names on a spritesheet differ between legacy 8-row and current 9-row
/// petdex atlases; [PetInfo.rowIndexFor] resolves the aliases.
enum HermesPetState {
  idle,
  waiting,
  review,
  run,
  wave,
  jump,
  failed;

  static HermesPetState fromName(String? value) {
    for (final state in HermesPetState.values) {
      if (state.name == value) return state;
    }
    return HermesPetState.idle;
  }
}

/// Cheap active-pet metadata, also the shape of a `pet.changed` event.
class HermesPetMeta {
  final bool enabled;
  final String? slug;
  final String? displayName;
  final double? scale;
  final String? spritesheetRevision;

  const HermesPetMeta({
    required this.enabled,
    this.slug,
    this.displayName,
    this.scale,
    this.spritesheetRevision,
  });

  factory HermesPetMeta.fromJson(Map<String, dynamic> json) {
    return HermesPetMeta(
      enabled: json['enabled'] == true,
      slug: _string(json['slug']),
      displayName: _string(json['displayName']),
      scale: _double(json['scale']),
      spritesheetRevision: _string(json['spritesheetRevision']),
    );
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        if (slug != null) 'slug': slug,
        if (displayName != null) 'displayName': displayName,
        if (scale != null) 'scale': scale,
        if (spritesheetRevision != null)
          'spritesheetRevision': spritesheetRevision,
      };

  /// A gateway that answers without a revision cannot prove a cached sheet is
  /// still current, so callers must treat its bytes as unknown.
  bool sameSheetAs(HermesPetMeta other) =>
      enabled == other.enabled &&
      _canonical(slug) == _canonical(other.slug) &&
      (spritesheetRevision == null ||
          other.spritesheetRevision == null ||
          spritesheetRevision == other.spritesheetRevision);
}

/// Full renderer payload from `pet.info`.
///
/// The gateway may omit `spritesheetBase64` and set
/// `spritesheetUnchanged` when the caller sent a `knownRevision` it still
/// holds. [bytes] is then null and the caller should reuse its cached sheet.
class HermesPetInfo {
  static const int defaultFrameWidth = 192;
  static const int defaultFrameHeight = 208;
  static const int defaultFramesPerState = 6;
  static const int defaultLoopMs = 1100;
  static const double defaultScale = 0.33;

  /// Canonical Hermes name -> accepted spritesheet row names, in preference
  /// order. Mirrors `agent/pet/constants.py::STATE_ALIASES`.
  static const Map<String, List<String>> rowAliases = {
    'idle': ['idle'],
    'wave': ['wave', 'waving'],
    'run': ['run', 'running', 'running-right', 'running-left'],
    'failed': ['failed'],
    'review': ['review'],
    'jump': ['jump', 'jumping'],
    'waiting': ['waiting'],
  };

  final bool enabled;
  final String? slug;
  final String? displayName;
  final String? mime;
  final String? spritesheetBase64;
  final String? spritesheetRevision;
  final bool spritesheetUnchanged;
  final int frameWidth;
  final int frameHeight;
  final int framesPerState;
  final Map<String, int> framesByState;
  final Map<String, int> framesByRow;
  final int loopMs;
  final double scale;
  final List<String> stateRows;

  const HermesPetInfo({
    required this.enabled,
    this.slug,
    this.displayName,
    this.mime,
    this.spritesheetBase64,
    this.spritesheetRevision,
    this.spritesheetUnchanged = false,
    this.frameWidth = defaultFrameWidth,
    this.frameHeight = defaultFrameHeight,
    this.framesPerState = defaultFramesPerState,
    this.framesByState = const {},
    this.framesByRow = const {},
    this.loopMs = defaultLoopMs,
    this.scale = defaultScale,
    this.stateRows = const [],
  });

  factory HermesPetInfo.fromJson(Map<String, dynamic> json) {
    return HermesPetInfo(
      enabled: json['enabled'] == true,
      slug: _string(json['slug']),
      displayName: _string(json['displayName']),
      mime: _string(json['mime']),
      spritesheetBase64: _string(json['spritesheetBase64']),
      spritesheetRevision: _string(json['spritesheetRevision']),
      spritesheetUnchanged: json['spritesheetUnchanged'] == true,
      frameWidth: _positiveInt(json['frameW'], defaultFrameWidth),
      frameHeight: _positiveInt(json['frameH'], defaultFrameHeight),
      framesPerState: _positiveInt(json['framesPerState'], defaultFramesPerState),
      framesByState: _intMap(json['framesByState']),
      framesByRow: _intMap(json['framesByRow']),
      loopMs: _positiveInt(json['loopMs'], defaultLoopMs),
      scale: _double(json['scale']) ?? defaultScale,
      stateRows: _stringList(json['stateRows']),
    );
  }

  /// Decoded sprite bytes, or null when the gateway reused a cached sheet.
  Uint8List? decodedBytes() {
    final raw = spritesheetBase64;
    if (raw == null || raw.isEmpty) return null;
    try {
      final bytes = base64.decode(raw);
      return bytes.isEmpty ? null : Uint8List.fromList(bytes);
    } catch (_) {
      return null;
    }
  }

  /// Row name on this particular sheet for a canonical Hermes state.
  String rowNameFor(HermesPetState state) {
    final aliases = rowAliases[state.name] ?? [state.name];
    if (stateRows.isEmpty) return aliases.first;
    for (final alias in aliases) {
      if (stateRows.contains(alias)) return alias;
    }
    return stateRows.first;
  }

  int rowIndexFor(HermesPetState state) {
    if (stateRows.isEmpty) return 0;
    final index = stateRows.indexOf(rowNameFor(state));
    return index < 0 ? 0 : index;
  }

  /// Frame count for a state, using the sheet's own row counts when present.
  int frameCountFor(HermesPetState state) {
    final row = framesByRow[rowNameFor(state)];
    if (row != null && row > 0) return row;
    final canonical = framesByState[state.name];
    if (canonical != null && canonical > 0) return canonical;
    return framesPerState;
  }

  /// Cacheable geometry. The sheet bytes live in [PetSpriteCache], not here:
  /// re-writing a multi-MB base64 string into SharedPreferences on every load
  /// would defeat the point of caching.
  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        if (slug != null) 'slug': slug,
        if (displayName != null) 'displayName': displayName,
        if (mime != null) 'mime': mime,
        if (spritesheetRevision != null)
          'spritesheetRevision': spritesheetRevision,
        'frameW': frameWidth,
        'frameH': frameHeight,
        'framesPerState': framesPerState,
        'framesByState': framesByState,
        'framesByRow': framesByRow,
        'loopMs': loopMs,
        'scale': scale,
        'stateRows': stateRows,
      };

  HermesPetMeta get meta => HermesPetMeta(
        enabled: enabled,
        slug: slug,
        displayName: displayName,
        scale: scale,
        spritesheetRevision: spritesheetRevision,
      );
}

/// One row of `pet.gallery`: a petdex entry plus its local install state.
class HermesPetGalleryEntry {
  final String slug;
  final String displayName;
  final bool installed;
  final String spritesheetUrl;
  final bool? curated;
  final bool generated;

  const HermesPetGalleryEntry({
    required this.slug,
    required this.displayName,
    required this.installed,
    this.spritesheetUrl = '',
    this.curated,
    this.generated = false,
  });

  factory HermesPetGalleryEntry.fromJson(Map<String, dynamic> json) {
    final slug = _string(json['slug']);
    if (slug == null) {
      throw const FormatException('A pet gallery entry requires a slug');
    }
    return HermesPetGalleryEntry(
      slug: slug,
      displayName: _string(json['displayName']) ?? slug,
      installed: json['installed'] == true,
      spritesheetUrl: _string(json['spritesheetUrl']) ?? '',
      curated: json.containsKey('curated') ? json['curated'] == true : null,
      generated: json['generated'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
        'slug': slug,
        'displayName': displayName,
        'installed': installed,
        'spritesheetUrl': spritesheetUrl,
        if (curated != null) 'curated': curated,
        'generated': generated,
      };
}

/// The full `pet.gallery` payload.
class HermesPetGallery {
  final bool enabled;
  final String active;
  final List<HermesPetGalleryEntry> pets;

  const HermesPetGallery({
    required this.enabled,
    required this.active,
    required this.pets,
  });

  factory HermesPetGallery.fromJson(Map<String, dynamic> json) {
    final rawPets = json['pets'];
    final pets = rawPets is List
        ? rawPets
            .whereType<Map>()
            .map(
              (pet) => HermesPetGalleryEntry.fromJson(
                Map<String, dynamic>.from(pet),
              ),
            )
            .toList(growable: false)
        : const <HermesPetGalleryEntry>[];
    return HermesPetGallery(
      enabled: json['enabled'] == true,
      active: _string(json['active']) ?? '',
      pets: pets,
    );
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'active': active,
        'pets': [for (final pet in pets) pet.toJson()],
      };
}

String? _canonical(String? value) {
  final trimmed = value?.trim();
  return trimmed == null || trimmed.isEmpty ? null : trimmed;
}

String? _string(Object? value) => _canonical(value is String ? value : null);

int _positiveInt(Object? value, int fallback) {
  final number = value is num ? value.toInt() : null;
  return number != null && number > 0 ? number : fallback;
}

double? _double(Object? value) {
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value.trim());
  return null;
}

Map<String, int> _intMap(Object? value) {
  if (value is! Map) return const {};
  final result = <String, int>{};
  value.forEach((key, item) {
    final name = _canonical(key is String ? key : null);
    if (name != null && item is num) result[name] = item.toInt();
  });
  return Map.unmodifiable(result);
}

List<String> _stringList(Object? value) {
  if (value is! List) return const [];
  final result = <String>[
    for (final item in value)
      if (item is String && _canonical(item) != null) item.trim(),
  ];
  return List.unmodifiable(result);
}
