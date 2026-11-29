// Copyright 2024 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import '../shared/util.dart';
import 'primitives.dart';

abstract class BaseLocalCache {
  BaseLocalCache({bool onlyRefs = false}) : _onlyRefs = onlyRefs;

  final bool _onlyRefs;
  // Values are `Ref`s or object ids (`"5R"`): both key the RefSetCache
  // through `toString()`, as in pdf.js.
  final Map<String, Object> _nameRefMap = <String, Object>{};
  final Map<String, dynamic> _imageMap = <String, dynamic>{};
  final RefSetCache _imageCache = RefSetCache();

  dynamic getByName(String name) {
    if (_onlyRefs) {
      throw UnsupportedError('Should not call getByName method on onlyRefs cache.');
    }
    final ref = _nameRefMap[name];
    if (ref != null) {
      return getByRef(ref);
    }
    return _imageMap[name];
  }

  dynamic getByRef(Object? ref) {
    if (ref == null) return null;
    return _imageCache.get(ref);
  }

  void set(String? name, Object? ref, dynamic data);
}

class LocalImageCache extends BaseLocalCache {
  @override
  void set(String? name, Object? ref, dynamic data) {
    if (name == null) {
      throw ArgumentError('LocalImageCache.set - expected "name" argument.');
    }
    if (ref != null) {
      if (_imageCache.has(ref)) {
        return;
      }
      _nameRefMap[name] = ref;
      _imageCache.put(ref, data);
      return;
    }
    if (_imageMap.containsKey(name)) {
      return;
    }
    _imageMap[name] = data;
  }
}

class LocalColorSpaceCache extends BaseLocalCache {
  @override
  void set(String? name, Object? ref, dynamic data) {
    if (name == null && ref == null) {
      throw ArgumentError(
        'LocalColorSpaceCache.set - expected "name" and/or "ref" argument.',
      );
    }
    if (ref != null) {
      if (_imageCache.has(ref)) {
        return;
      }
      if (name != null) {
        _nameRefMap[name] = ref;
      }
      _imageCache.put(ref, data);
      return;
    }
    if (name != null && _imageMap.containsKey(name)) {
      return;
    }
    if (name != null) {
      _imageMap[name] = data;
    }
  }
}

class LocalFunctionCache extends BaseLocalCache {
  LocalFunctionCache() : super(onlyRefs: true);

  @override
  void set(String? name, Object? ref, dynamic data) {
    if (ref == null) {
      throw ArgumentError('LocalFunctionCache.set - expected "ref" argument.');
    }
    if (_imageCache.has(ref)) {
      return;
    }
    _imageCache.put(ref, data);
  }
}

class LocalGStateCache extends BaseLocalCache {
  @override
  void set(String? name, Object? ref, dynamic data) {
    if (name == null) {
      throw ArgumentError('LocalGStateCache.set - expected "name" argument.');
    }
    if (ref != null) {
      if (_imageCache.has(ref)) {
        return;
      }
      _nameRefMap[name] = ref;
      _imageCache.put(ref, data);
      return;
    }
    if (_imageMap.containsKey(name)) {
      return;
    }
    _imageMap[name] = data;
  }
}

class LocalTilingPatternCache extends BaseLocalCache {
  LocalTilingPatternCache() : super(onlyRefs: true);

  @override
  void set(String? name, Object? ref, dynamic data) {
    if (ref == null) {
      throw ArgumentError('LocalTilingPatternCache.set - expected "ref" argument.');
    }
    if (_imageCache.has(ref)) {
      return;
    }
    _imageCache.put(ref, data);
  }
}

class RegionalImageCache extends BaseLocalCache {
  RegionalImageCache() : super(onlyRefs: true);

  @override
  void set(String? name, Object? ref, dynamic data) {
    if (ref == null) {
      throw ArgumentError('RegionalImageCache.set - expected "ref" argument.');
    }
    if (_imageCache.has(ref)) {
      return;
    }
    _imageCache.put(ref, data);
  }
}

class GlobalImageCache {
  static const int numPagesThreshold = 2;
  static const int minImagesToCache = 10;
  static const int maxByteSize = 50000000;

  final RefSet _decodeFailedSet = RefSet();
  final RefSetCache _refCache = RefSetCache();
  final RefSetCache _imageCache = RefSetCache();

  int get _byteSize {
    var byteSize = 0;
    for (final imageData in _imageCache.values) {
      if (imageData is Map && imageData['byteSize'] is int) {
        byteSize += imageData['byteSize'] as int;
      } else {
        try {
          final value = (imageData as dynamic).byteSize;
          if (value is int) {
            byteSize += value;
          }
        } catch (_) {}
      }
    }
    return byteSize;
  }

  bool get _cacheLimitReached {
    if (_imageCache.size < minImagesToCache) {
      return false;
    }
    return _byteSize >= maxByteSize;
  }

  bool shouldCache(Object ref, int pageIndex) {
    var pageIndexSet = _refCache.get(ref) as Set<int>?;
    if (pageIndexSet == null) {
      pageIndexSet = <int>{};
      _refCache.put(ref, pageIndexSet);
    }
    pageIndexSet.add(pageIndex);

    if (pageIndexSet.length < numPagesThreshold) {
      return false;
    }
    if (!_imageCache.has(ref) && _cacheLimitReached) {
      return false;
    }
    return true;
  }

  void addDecodeFailed(Object ref) {
    _decodeFailedSet.put(ref);
  }

  bool hasDecodeFailed(Object ref) {
    return _decodeFailedSet.has(ref);
  }

  void addByteSize(Object ref, int byteSize) {
    final imageData = _imageCache.get(ref);
    if (imageData == null) {
      return;
    }
    if (imageData is Map) {
      if (imageData['byteSize'] != null) {
        return;
      }
      imageData['byteSize'] = byteSize;
      return;
    }
    try {
      if ((imageData as dynamic).byteSize != null) {
        return;
      }
      (imageData as dynamic).byteSize = byteSize;
    } catch (_) {}
  }

  dynamic getData(Object ref, int pageIndex) {
    final pageIndexSet = _refCache.get(ref) as Set<int>?;
    if (pageIndexSet == null || pageIndexSet.length < numPagesThreshold) {
      return null;
    }
    final imageData = _imageCache.get(ref);
    if (imageData == null) {
      return null;
    }
    pageIndexSet.add(pageIndex);
    return imageData;
  }

  void setData(Object ref, dynamic data) {
    if (!_refCache.has(ref)) {
      throw StateError(
        'GlobalImageCache.setData - expected "shouldCache" to have been called.',
      );
    }
    if (_imageCache.has(ref)) {
      return;
    }
    if (_cacheLimitReached) {
      warn('GlobalImageCache.setData - cache limit reached.');
      return;
    }
    _imageCache.put(ref, data);
  }

  void clear({bool onlyData = false}) {
    if (!onlyData) {
      _decodeFailedSet.clear();
      _refCache.clear();
    }
    _imageCache.clear();
  }
}
