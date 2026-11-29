// Copyright 2020 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `src/display/annotation_storage.js`.
library;

import '../shared/js_compat.dart';
import '../shared/murmurhash3.dart';

const Map<String, dynamic> serializableEmpty = {
  'map': null,
  'hash': '',
  'transfer': null,
};

/// The members of an annotation editor used by the [AnnotationStorage].
///
/// Upstream checks `value instanceof AnnotationEditor`; the editors import
/// `package:web`, so in order to keep this file importable from the VM, the
/// storage relies on this interface (implemented by `AnnotationEditor`).
abstract interface class AnnotationStorageEditor {
  /// The id of the existing annotation edited by this editor (if any).
  String? get annotationElementId;

  /// Upstream `editor.constructor._type` (e.g. `"ink"`).
  String get editorType;

  /// Serialize the editor (`null` when there's nothing to save).
  Map<String, Object?>? serialize({bool isForCopying = false, Object? context});

  bool get hasEditedComment;

  bool get hasDeletedComment;

  /// The telemetry data to use when saving/printing.
  Map<String, Object?>? get telemetryFinalData;

  /// Upstream `static computeTelemetryFinalData(data)` of the editor class:
  /// [data] maps each telemetry key to the number of occurrences of each
  /// value.
  Map<String, Object?>? computeTelemetryFinalData(
    Map<String, Map<Object?, int>> data,
  );

  /// Update the editor with some data coming from the annotation layer.
  void updateFromAnnotationLayer(Map<String, Object?> data);
}

/// Key/value storage for annotation data in forms.
class AnnotationStorage {
  bool _modified = false;

  Map<String, dynamic>? _modifiedIds;

  Map<String?, AnnotationStorageEditor>? _editorsMap;

  final Map<String, dynamic> _storage = {};

  // Callbacks to signal when the modification state is set or reset.
  // This is used by the viewer to only bind on `beforeunload` if forms
  // are actually edited to prevent doing so unconditionally since that
  // can have undesirable effects.
  void Function()? onSetModified;

  void Function()? onResetModified;

  /// Called with the editor type (or `null` when no editor remains).
  void Function(dynamic type)? onAnnotationEditor;

  AnnotationStorage();

  /// Get the value for a given key if it exists, or return the default value.
  dynamic getValue(String key, dynamic defaultValue) {
    final value = _storage[key];
    if (value == null) {
      return defaultValue;
    }
    if (defaultValue is Map && value is Map) {
      // `Object.assign(defaultValue, value)`.
      return {...defaultValue, ...value};
    }
    return value;
  }

  /// Get the value for a given key.
  dynamic getRawValue(String key) => _storage[key];

  /// Remove a value from the storage.
  void remove(String key) {
    if (!_storage.containsKey(key)) {
      return;
    }
    final storedValue = _storage[key];
    if (storedValue is AnnotationStorageEditor) {
      _editorsMap?.remove(storedValue.annotationElementId);
    }
    _storage.remove(key);

    if (_storage.isEmpty) {
      resetModified();
    }

    if (_storage.values.any((v) => v is AnnotationStorageEditor)) {
      return;
    }
    onAnnotationEditor?.call(null);
  }

  /// Set the value for a given key.
  void setValue(String key, dynamic value) {
    final obj = _storage[key];
    var modified = false;
    if (obj != null || _storage.containsKey(key)) {
      if (obj is Map && value is Map) {
        for (final entry in value.entries) {
          if (obj[entry.key] != entry.value) {
            modified = true;
            obj[entry.key] = entry.value;
          }
        }
      } else if (!identical(obj, value)) {
        // Upstream copies the own properties of `value` into the stored
        // object; for non-map values this amounts to replacing it.
        modified = true;
        _storage[key] = value is Map ? Map<String, dynamic>.from(value) : value;
      }
    } else {
      modified = true;
      // The maps are copied (with `dynamic` values) since the caller's map
      // can be typed too narrowly for the values merged later.
      _storage[key] = value is Map ? Map<String, dynamic>.from(value) : value;
    }
    if (modified) {
      _setModified();
    }

    if (value is AnnotationStorageEditor) {
      (_editorsMap ??= {})[value.annotationElementId] = value;
      onAnnotationEditor?.call(value.editorType);
    }
  }

  /// Check if the storage contains the given key.
  bool has(String key) => _storage.containsKey(key);

  int get size => _storage.length;

  void _setModified() {
    if (!_modified) {
      _modified = true;
      onSetModified?.call();
    }
  }

  void resetModified() {
    if (_modified) {
      _modified = false;
      onResetModified?.call();
    }
  }

  PrintAnnotationStorage get print => PrintAnnotationStorage(this);

  /// PLEASE NOTE: Only intended for usage within the API itself.
  ///
  /// The editors are serialized (`editor.serialize(isForCopying: false,
  /// context: ...)`, with a context shared by all the editors), and the hash
  /// is computed on the JSON representation of the values, like
  /// `JSON.stringify` does (see [jsJsonStringify]).
  Map<String, dynamic> get serializable {
    if (_storage.isEmpty) {
      return serializableEmpty;
    }
    final map = <String, dynamic>{};
    final hash = MurmurHash3_64();
    final transfer = <dynamic>[];
    final context = <String, Object?>{};
    var hasBitmap = false;

    for (final MapEntry(:key, value: val) in _storage.entries) {
      final Object? serialized = val is AnnotationStorageEditor
          ? val.serialize(isForCopying: false, context: context)
          : val;
      if (val is Map && val['page'] != null) {
        final page = val['page'];
        if (page is AnnotationStoragePage) {
          val['pageIndex'] = page.pageIndex;
        }
        val.remove('page');
      }
      if (serialized != null) {
        map[key] = serialized;

        hash.update('$key:${jsJsonStringify(serialized)}');
        hasBitmap =
            hasBitmap || (serialized is Map && serialized['bitmap'] != null);
      }
    }

    if (hasBitmap) {
      // We must transfer the bitmap data separately, since it can be changed
      // during serialization with SVG images.
      for (final value in map.values) {
        if (value is Map && value['bitmap'] != null) {
          transfer.add(value['bitmap']);
        }
      }
    }

    return map.isNotEmpty
        ? {'map': map, 'hash': hash.hexdigest(), 'transfer': transfer}
        : serializableEmpty;
  }

  /// The statistics about the editors (for the telemetry), or `null`.
  Map<String, Object?>? get editorStats {
    Map<String, Object?>? stats;
    final typeToEditor = <String, AnnotationStorageEditor>{};
    final counters = <String, Map<String, Map<Object?, int>>>{};
    var numberOfEditedComments = 0;
    var numberOfDeletedComments = 0;
    for (final value in _storage.values) {
      if (value is! AnnotationStorageEditor) {
        final popup = value is Map ? value['popup'] : null;
        if (popup != null && popup != false) {
          if (popup is Map && popup['deleted'] == true) {
            numberOfDeletedComments += 1;
          } else {
            numberOfEditedComments += 1;
          }
        }
        continue;
      }
      // Upstream reads an `isCommentDeleted` property which doesn't exist on
      // the editors; `hasDeletedComment` is what it means.
      if (value.hasDeletedComment) {
        numberOfDeletedComments += 1;
      } else if (value.hasEditedComment) {
        numberOfEditedComments += 1;
      }
      final editorStats = value.telemetryFinalData;
      if (editorStats == null) {
        continue;
      }
      final type = '${editorStats['type']}';
      typeToEditor.putIfAbsent(type, () => value);
      final map = counters.putIfAbsent(type, () => {});
      for (final MapEntry(:key, value: val) in editorStats.entries) {
        if (key == 'type') {
          continue;
        }
        final valueCounters = map.putIfAbsent(key, () => {});
        valueCounters[val] = (valueCounters[val] ?? 0) + 1;
      }
    }
    if (counters.isNotEmpty) {
      stats = {...counters};
    }
    if (numberOfDeletedComments > 0 || numberOfEditedComments > 0) {
      stats ??= {};
      stats['comments'] = {
        'deleted': numberOfDeletedComments,
        'edited': numberOfEditedComments,
      };
    }
    if (stats == null) {
      return null;
    }
    for (final MapEntry(key: type, value: editor) in typeToEditor.entries) {
      stats[type] = editor.computeTelemetryFinalData(counters[type]!);
    }
    return stats;
  }

  void resetModifiedIds() {
    _modifiedIds = null;
  }

  /// Update the editor associated with the existing annotation
  /// [annotationId] with some [data] coming from the annotation layer.
  /// Returns `true` if such an editor exists.
  bool updateEditor(String annotationId, Map<String, Object?> data) {
    final value = _editorsMap?[annotationId];
    if (value != null) {
      value.updateFromAnnotationLayer(data);
      return true;
    }
    return false;
  }

  /// The editor associated with the existing annotation [annotationId].
  AnnotationStorageEditor? getEditor(String annotationId) =>
      _editorsMap?[annotationId];

  /// `{ids: Set<String>, hash: String}`.
  Map<String, dynamic> get modifiedIds {
    final cached = _modifiedIds;
    if (cached != null) {
      return cached;
    }
    final ids = <String>[];
    final editorsMap = _editorsMap;
    if (editorsMap != null) {
      for (final value in editorsMap.values) {
        if (value.serialize() == null) {
          continue;
        }
        final id = value.annotationElementId;
        if (id != null) {
          ids.add(id);
        }
      }
    }
    return _modifiedIds = {
      'ids': ids.toSet(),
      'hash': ids.join(','),
    };
  }

  Iterable<MapEntry<String, dynamic>> get entries => _storage.entries;
}

/// A page stored in a value of the storage (upstream `val.page`, replaced by
/// its `pageIndex` when serializing).
abstract interface class AnnotationStoragePage {
  int get pageIndex;
}

/// Deep copy of the serialized data (upstream `structuredClone`).
Object? _clone(Object? value) {
  if (value is Map) {
    return <String, dynamic>{
      for (final MapEntry(:key, value: v) in value.entries) '$key': _clone(v),
    };
  }
  if (value is List && value is! List<num>) {
    return [for (final v in value) _clone(v)];
  }
  return value;
}

/// A special [AnnotationStorage] for use during printing, where the
/// serializable data is *frozen* upon initialization, to prevent scripting from
/// modifying its contents. (Necessary since printing is triggered synchronously
/// in browsers.)
class PrintAnnotationStorage extends AnnotationStorage {
  late final Map<String, dynamic> _serializable;

  PrintAnnotationStorage(AnnotationStorage parent) {
    final parentSerializable = parent.serializable;
    if (identical(parentSerializable, serializableEmpty)) {
      _serializable = serializableEmpty;
      return;
    }
    final map = parentSerializable['map'] as Map<String, dynamic>?;
    final hash = parentSerializable['hash'] as String? ?? '';
    // Create a *copy* of the data, since Objects are passed by reference.
    final clone = map == null ? null : _clone(map) as Map<String, dynamic>;
    // The `PrintAnnotationStorage` instance is re-used for all pages,
    // hence we cannot transfer the data since that breaks printing.
    _serializable = {'map': clone, 'hash': hash, 'transfer': const []};
  }

  @override
  PrintAnnotationStorage get print {
    throw UnsupportedError('Should not call PrintAnnotationStorage.print');
  }

  /// PLEASE NOTE: Only intended for usage within the API itself.
  @override
  Map<String, dynamic> get serializable => _serializable;

  @override
  Map<String, dynamic> get modifiedIds => {
        'ids': <String>{},
        'hash': '',
      };
}
