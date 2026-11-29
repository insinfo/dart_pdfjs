// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import '../../shared/util.dart';
import 'namespaces.dart';
import 'setup.dart';
import 'som.dart';
import 'template.dart';
import 'xfa_object.dart';

final int _nsDatasets = NamespaceIds.datasets.id;

Text _createText(String content) {
  final node = Text(XFAAttributes());
  node.$content = content;
  return node;
}

class Binder {
  Binder(this.root)
      : datasets = root['datasets'] as XFAObject?,
        data = (root['datasets'] as XFAObject?)?['data'] as XFAObject? ??
            XmlObject(NamespaceIds.datasets.id, 'data') {
    emptyMerge = data.$getChildren().isEmpty;

    root['form'] = form = (root['template'] as XFAObject).$clone();
  }

  final XFAObject root;
  final XFAObject? datasets;
  final XFAObject data;
  late final bool emptyMerge;
  late final XFAObject form;

  /// Upstream `this._mergeMode` (`undefined` until the first subform).
  bool? _mergeMode;

  bool _isConsumeData() => !emptyMerge && (_mergeMode ?? false);

  bool _isMatchTemplate() => !_isConsumeData();

  XFAObject bind() {
    _bindElement(form, data);
    return form;
  }

  XFAObject getData() => data;

  void _bindValue(XFAObject formNode, XFANode data, String? picture) {
    // Nodes must have the same "type": container or value.
    // Here we make the link between form node and
    // data node (through $data property): we'll use it
    // to save form data.

    formNode.$data = data;
    if (formNode.$hasSettableValue()) {
      if (data.$isDataValue()) {
        final value = data.$getDataValue();
        // TODO: use picture.
        formNode.$setValue(_createText(value ?? ''));
      } else if (formNode is Field &&
          formNode.ui?.choiceList?.open == 'multiSelect') {
        final value = (data as XFAObject)
            .$getChildren()
            .map((child) => (child.$content as String? ?? '').trim())
            .join('\n');
        formNode.$setValue(_createText(value));
      } else if (_isConsumeData()) {
        warn('XFA - Nodes haven\'t the same type.');
      }
    } else if (!data.$isDataValue() || _isMatchTemplate()) {
      _bindElement(formNode, data as XFAObject);
    } else {
      warn('XFA - Nodes haven\'t the same type.');
    }
  }

  XFANode? _findDataByNameToConsume(
    String name,
    bool isValue,
    XFAObject dataNode,
    bool global,
  ) {
    if (name.isEmpty) {
      return null;
    }

    // Firstly, we try to find a node with the given name:
    //  - in dataNode;
    //  - if not found, then in parent;
    //  - and if not in found, then in grand-parent.
    XFAObject? current = dataNode;
    for (var i = 0; i < 3 && current != null; i++) {
      if (current is XmlObject) {
        final generator = current.$getRealChildrenByNameIt(
          name,
          /* allTransparent = */ false,
          /* skipConsumed = */ true,
        );
        // Try to find a match of the same kind.
        for (final match in generator) {
          if (isValue == match.$isDataValue()) {
            return match;
          }
        }
      }
      if (current.$namespaceId == NamespaceIds.datasets.id &&
          current.$nodeName == 'data') {
        break;
      }
      current = current.$getParent();
    }

    if (!global) {
      return null;
    }

    final data = this.data;
    if (data is! XmlObject) {
      return null;
    }

    // Secondly, if global try to find it just under the root of datasets
    // (which is the location of global variables).
    final match = data
        .$getRealChildrenByNameIt(
          name,
          /* allTransparent = */ true,
          /* skipConsumed = */ false,
        )
        .firstOrNull;
    if (match != null) {
      return match;
    }

    // Thirdly, try to find it in attributes.
    final attribute =
        data.$getAttributeIt(name, /* skipConsumed = */ true).firstOrNull;
    if (attribute != null && attribute.$isDataValue()) {
      return attribute;
    }

    return null;
  }

  void _setProperties(XFAObject formNode, XFANode dataNode) {
    // For example:
    // <field name="LastName" ...>
    //   <setProperty ref="$data.Main.Style.NameFont" target="font.typeface"/>
    //   <setProperty ref="$data.Main.Style.NameSize" target="font.size"/>
    //   <setProperty ref="$data.Main.Help.LastName" target="assist.toolTip"/>
    // </field>

    if (!formNode.hasOwn('setProperty')) {
      return;
    }

    final setProperties = formNode['setProperty'] as XFAObjectArray;
    for (final setProperty in setProperties.children.cast<SetProperty>()) {
      final ref = setProperty.ref;
      final target = setProperty.target;
      final connection = setProperty.connection;
      if (connection.isNotEmpty) {
        // TODO: evaluate if we should implement this feature.
        // Skip for security reasons.
        continue;
      }
      if (ref.isEmpty) {
        continue;
      }

      final nodes = searchNode(
        root,
        dataNode is XFAObject ? dataNode : null,
        ref,
        dotDotAllowed: false,
        useCache: false,
      );
      if (nodes == null) {
        warn('XFA - Invalid reference: $ref.');
        continue;
      }
      final node = nodes[0];

      if (!node.$isDescendent(data)) {
        warn('XFA - Invalid node: must be a data node.');
        continue;
      }

      final targetNodes = searchNode(
        root,
        formNode,
        target,
        dotDotAllowed: false,
        useCache: false,
      );
      if (targetNodes == null) {
        warn('XFA - Invalid target: $target.');
        continue;
      }
      final targetNode = targetNodes[0];

      if (!targetNode.$isDescendent(formNode)) {
        warn('XFA - Invalid target: must be a property or subproperty.');
        continue;
      }

      final targetParent = targetNode.$getParent();
      if (targetNode is SetProperty || targetParent is SetProperty) {
        warn(
          'XFA - Invalid target: cannot be a setProperty or one of its '
          'properties.',
        );
        continue;
      }

      if (targetNode is BindItems || targetParent is BindItems) {
        warn(
          'XFA - Invalid target: cannot be a bindItems or one of its '
          'properties.',
        );
        continue;
      }

      final content = node.$text();
      final name = targetNode.$nodeName;

      if (targetNode is XFAAttribute) {
        // Upstream creates a new instance of the parent class with the new
        // attribute value in order to get the parsed value.
        final attrs = XFAAttributes({name: content});
        final namespace = _namespaceFor(targetParent!.$namespaceId);
        final obj = namespace?.$buildXFAObject(targetParent.$nodeName, attrs);
        if (obj != null) {
          targetParent[name] = obj[name];
        }
        continue;
      }

      if (targetNode is! XFAObject || !targetNode.$hasContent) {
        warn('XFA - Invalid node to use in setProperty');
        continue;
      }

      targetNode.$data = node;
      targetNode.$content = content;
      targetNode.$finalize();
    }
  }

  static XFANamespace? _namespaceFor(int nsId) {
    for (final MapEntry(key: name, value: id) in NamespaceIds.entries.entries) {
      if (id.id == nsId) {
        return NamespaceSetUp.all[name];
      }
    }
    return null;
  }

  void _bindItems(XFAObject formNode, XFANode dataNode) {
    // For example:
    // <field name="CardName"...>
    //   <bindItems ref="$data.main.ccs.cc[*]" labelRef="uiname"
    //              valueRef="token"/>
    //   <ui><choiceList/></ui>
    // </field>

    if (!formNode.hasOwn('items') ||
        !formNode.hasOwn('bindItems') ||
        (formNode['bindItems'] as XFAObjectArray).isEmpty()) {
      return;
    }

    final items = formNode['items'] as XFAObjectArray;
    for (final item in List<XFAObject>.of(items.children)) {
      formNode.$removeChild(item);
    }

    items.clear();

    final labels = Items(XFAAttributes());
    final values = Items(XFAAttributes());

    formNode.$appendChild(labels);
    items.push(labels);

    formNode.$appendChild(values);
    items.push(values);

    final bindItems = formNode['bindItems'] as XFAObjectArray;
    for (final bindItem in bindItems.children.cast<BindItems>()) {
      final ref = bindItem.ref;
      final labelRef = bindItem.labelRef;
      final valueRef = bindItem.valueRef;
      final connection = bindItem.connection;
      if (connection.isNotEmpty) {
        // TODO: evaluate if we should implement this feature.
        // Skip for security reasons.
        continue;
      }
      if (ref.isEmpty) {
        continue;
      }

      final nodes = searchNode(
        root,
        dataNode is XFAObject ? dataNode : null,
        ref,
        dotDotAllowed: false,
        useCache: false,
      );
      if (nodes == null) {
        warn('XFA - Invalid reference: $ref.');
        continue;
      }
      for (final node in nodes) {
        if (!node.$isDescendent(datasets)) {
          warn('XFA - Invalid ref ($ref): must be a datasets child.');
          continue;
        }

        final labelNodes = searchNode(
          root,
          node is XFAObject ? node : null,
          labelRef,
          dotDotAllowed: true,
          useCache: false,
        );
        if (labelNodes == null) {
          warn('XFA - Invalid label: $labelRef.');
          continue;
        }
        final labelNode = labelNodes[0];

        if (!labelNode.$isDescendent(datasets)) {
          warn('XFA - Invalid label: must be a datasets child.');
          continue;
        }

        final valueNodes = searchNode(
          root,
          node is XFAObject ? node : null,
          valueRef,
          dotDotAllowed: true,
          useCache: false,
        );
        if (valueNodes == null) {
          warn('XFA - Invalid value: $valueRef.');
          continue;
        }
        final valueNode = valueNodes[0];

        if (!valueNode.$isDescendent(datasets)) {
          warn('XFA - Invalid value: must be a datasets child.');
          continue;
        }

        final label = _createText(labelNode.$text());
        final value = _createText(valueNode.$text());

        labels.$appendChild(label);
        labels.text.push(label);

        values.$appendChild(value);
        values.text.push(value);
      }
    }
  }

  void _bindOccurrences(
    XFAObject formNode,
    List<XFANode> matches,
    String? picture,
  ) {
    // Insert nodes which are not in the template but reflect
    // what we've in data tree.

    XFAObject? baseClone;
    if (matches.length > 1) {
      // Clone before binding to avoid bad state.
      baseClone = formNode.$clone();
      final occur = baseClone['occur'];
      if (occur is XFAObject) {
        baseClone.$removeChild(occur);
      }
      baseClone['occur'] = null;
    }

    _bindValue(formNode, matches[0], picture);
    _setProperties(formNode, matches[0]);
    _bindItems(formNode, matches[0]);

    if (matches.length == 1) {
      return;
    }

    final parent = formNode.$getParent()!;
    final name = formNode.$nodeName;
    final pos = parent.$indexOf(formNode);

    for (var i = 1, ii = matches.length; i < ii; i++) {
      final match = matches[i];
      final clone = baseClone!.$clone();
      (parent[name] as XFAObjectArray).push(clone);
      parent.$insertAt(pos + i, clone);

      _bindValue(clone, match, picture);
      _setProperties(clone, match);
      _bindItems(clone, match);
    }
  }

  void _createOccurrences(XFAObject formNode) {
    if (!emptyMerge) {
      return;
    }

    final occur = formNode['occur'];
    if (occur is! Occur || occur.initial <= 1) {
      return;
    }

    final parent = formNode.$getParent()!;
    final name = formNode.$nodeName;

    final siblings = parent[name];
    if (siblings is! XFAObjectArray) {
      return;
    }

    int currentNumber;
    final formName = formNode['name'];
    if (_isNonEmptyString(formName)) {
      currentNumber =
          siblings.children.where((e) => e['name'] == formName).length;
    } else {
      currentNumber = siblings.children.length;
    }

    final pos = parent.$indexOf(formNode) + 1;
    final ii = occur.initial - currentNumber;
    if (ii != 0) {
      final nodeClone = formNode.$clone();
      final cloneOccur = nodeClone['occur'];
      if (cloneOccur is XFAObject) {
        nodeClone.$removeChild(cloneOccur);
      }
      nodeClone['occur'] = null;
      siblings.push(nodeClone);
      parent.$insertAt(pos, nodeClone);

      for (var i = 1; i < ii; i++) {
        final clone = nodeClone.$clone();
        siblings.push(clone);
        parent.$insertAt(pos + i, clone);
      }
    }
  }

  (int, num) _getOccurInfo(XFAObject formNode) {
    final name = formNode['name'];
    final occur = formNode['occur'];
    if (occur is! Occur || !_isNonEmptyString(name)) {
      return (1, 1);
    }
    final max = occur.max == -1 ? double.infinity : occur.max;
    return (occur.min, max);
  }

  void _setAndBind(XFAObject formNode, XFANode dataNode) {
    _setProperties(formNode, dataNode);
    _bindItems(formNode, dataNode);
    _bindElement(formNode, dataNode as XFAObject);
  }

  void _bindElement(XFAObject formNode, XFAObject dataNode) {
    // Some nodes can be useless because min=0 so remove them
    // after the loop to avoid bad things.

    final uselessNodes = <XFAObject>[];

    _createOccurrences(formNode);

    // The children list can grow during the loop (occurrences are inserted):
    // iterate as a JS array iterator does.
    final children = formNode.$getChildren();
    for (var index = 0; index < children.length; index++) {
      final child = children[index];
      if (child.$data != null) {
        // Already bound.
        continue;
      }

      if (_mergeMode == null && child.$nodeName == 'subform') {
        _mergeMode = child['mergeMode'] == 'consumeData';

        // XFA specs p. 182:
        // The highest-level subform and the data node representing
        // the current record are special; they are always
        // bound even if their names don't match.
        final dataChildren = dataNode.$getChildren();
        if (dataChildren.isNotEmpty) {
          _bindOccurrences(child, [dataChildren[0]], null);
        } else if (emptyMerge) {
          final nsId =
              dataNode.$namespaceId == _nsDatasets ? -1 : dataNode.$namespaceId;
          final childName = child['name'];
          final dataChild = XmlObject(
            nsId,
            _isNonEmptyString(childName) ? childName as String : 'root',
          );
          child.$data = dataChild;
          dataNode.$appendChild(dataChild);
          _bindElement(child, dataChild);
        }
        continue;
      }

      if (!child.$isBindable()) {
        // The node cannot contain some new data so there is nothing
        // to create in the data node.
        continue;
      }

      var global = false;
      String? picture;
      String? ref;
      List<XFANode>? match;
      final bind = child['bind'];
      if (bind is Bind) {
        switch (bind.match) {
          case 'none':
            _setAndBind(child, dataNode);
            continue;
          case 'global':
            global = true;
          case 'dataRef':
            if (bind.ref.isEmpty) {
              warn('XFA - ref is empty in node ${child.$nodeName}.');
              _setAndBind(child, dataNode);
              continue;
            }
            ref = bind.ref;
          default:
            break;
        }
        final bindPicture = bind.picture;
        if (bindPicture != null) {
          picture = bindPicture.$content as String?;
        }
      }

      final (min, max) = _getOccurInfo(child);

      if (ref != null) {
        // Don't use a cache for searching: nodes can change during binding.
        match = searchNode(
          root,
          dataNode,
          ref,
          dotDotAllowed: true,
          useCache: false,
        );
        if (match == null) {
          // Nothing found: we must create some nodes in data in order
          // to have something to match with the given expression.
          // See http://citeseerx.ist.psu.edu/viewdoc/download?doi=10.1.1.364.2157&rep=rep1&type=pdf#page=199
          final created = createDataNode(data, dataNode, ref);
          if (created == null) {
            // For example if the node contains a .(...) then it isn't
            // findable.
            // TODO: remove this when .(...) is implemented.
            continue;
          }
          if (_isConsumeData()) {
            created.$consumed = true;
          }

          // Don't bind the value in newly created node because it's empty.
          _setAndBind(child, created);
          continue;
        } else {
          if (_isConsumeData()) {
            // Filter out consumed nodes.
            match = match.where((node) => !node.$consumed).toList();
          }
          if (match.length > max) {
            match = match.sublist(0, max.toInt());
          } else if (match.isEmpty) {
            match = null;
          }
          if (match != null && _isConsumeData()) {
            for (final node in match) {
              node.$consumed = true;
            }
          }
        }
      } else {
        final childName = child['name'];
        if (!_isNonEmptyString(childName)) {
          _setAndBind(child, dataNode);
          continue;
        }
        final name = childName as String;
        if (_isConsumeData()) {
          // In consumeData mode, search for the next node with the given name.
          // occurs.max gives us the max number of node to match.
          final matches = <XFANode>[];
          while (matches.length < max) {
            final found = _findDataByNameToConsume(
              name,
              child.$hasSettableValue(),
              dataNode,
              global,
            );

            if (found == null) {
              break;
            }
            found.$consumed = true;
            matches.add(found);
          }
          match = matches.isNotEmpty ? matches : null;
        } else {
          // If we've an empty merge, there are no reason
          // to make multiple bind so skip consumed nodes.
          final found = dataNode is XmlObject
              ? dataNode
                  .$getRealChildrenByNameIt(
                    name,
                    /* allTransparent = */ false,
                    /* skipConsumed = */ emptyMerge,
                  )
                  .firstOrNull
              : null;
          if (found == null) {
            // If there is no match (no data) and `min === 0` then
            // the container is entirely excluded.
            // https://www.pdfa.org/norm-refs/XFA-3_3.pdf#G12.1428332
            if (min == 0) {
              uselessNodes.add(child);
              continue;
            }
            // We're in matchTemplate mode so create a node in data to reflect
            // what we've in template.
            final nsId = dataNode.$namespaceId == _nsDatasets
                ? -1
                : dataNode.$namespaceId;
            final created = XmlObject(nsId, name);
            child.$data = created;
            if (emptyMerge) {
              created.$consumed = true;
            }
            dataNode.$appendChild(created);

            // Don't bind the value in newly created node because it's empty.
            _setAndBind(child, created);
            continue;
          }
          if (emptyMerge) {
            found.$consumed = true;
          }
          match = [found];
        }
      }

      if (match != null) {
        _bindOccurrences(child, match, picture);
      } else if (min > 0) {
        _setAndBind(child, dataNode);
      } else {
        uselessNodes.add(child);
      }
    }

    for (final node in uselessNodes) {
      node.$getParent()!.$removeChild(node);
    }
  }
}

/// JS truthiness of a value which is a string when defined.
bool _isNonEmptyString(Object? value) => value is String && value.isNotEmpty;
