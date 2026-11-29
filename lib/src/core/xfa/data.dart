// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'xfa_object.dart';

class DataHandler {
  DataHandler(XFAObject root, this.data)
      : dataset = root['datasets'] is XFAObject
            ? root['datasets'] as XFAObject
            : null;

  final XFAObject data;
  final XFAObject? dataset;

  /// [storage] maps the uids of the data nodes to annotation storage entries
  /// (`{value: ...}`).
  String serialize(Map<String, Object?> storage) {
    final stack = <(int, List<XFAObject>)>[(-1, data.$getChildren())];

    while (stack.isNotEmpty) {
      final (i, children) = stack.last;
      if (i + 1 == children.length) {
        stack.removeLast();
        continue;
      }

      stack.last = (i + 1, children);
      final child = children[i + 1];
      final storageEntry = storage[child.$uid];
      if (storageEntry != null) {
        child.$setValue(storageEntry);
      } else {
        final attributes = child.$getAttributes();
        for (final value in attributes.values) {
          final entry = storage[value.$uid];
          if (entry != null) {
            value.$setValue(entry);
            break;
          }
        }
      }

      final nodes = child.$getChildren();
      if (nodes.isNotEmpty) {
        stack.add((-1, nodes));
      }
    }

    final buf = <String>[
      '<xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">',
    ];
    final dataset = this.dataset;
    if (dataset != null) {
      // Dump nodes other than data: they can contains for example
      // some data for choice lists.
      for (final child in dataset.$getChildren()) {
        if (child.$nodeName != 'data') {
          child.$toString(buf);
        }
      }
    }
    data.$toString(buf);
    buf.add('</xfa:datasets>');

    return buf.join('');
  }
}
