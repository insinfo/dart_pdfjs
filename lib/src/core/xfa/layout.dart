// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'dart:math' as math;

import 'html_utils.dart';
import 'xfa_object.dart';

// Subform and ExclGroup have a layout so they share these functions.

/// How layout works ?
///
/// A container has an initial space (with a width and a height) to fit in,
/// which means that once all the children have been added then
/// the total width/height must be lower than the given ones in
/// the initial space.
/// So if the container has known dimensions and these ones are ok with the
/// space then continue else we return HTMLResult.FAILURE: it's up to the
/// parent to deal with this failure (e.g. if parent layout is lr-tb and
/// we fail to add a child at end of line (lr) then we try to add it on the
/// next line).
/// And then we run through the children, each child gets its initial space
/// in calling its parent $getAvailableSpace method
/// (see _filteredChildrenGenerator and $childrenToHTML in xfa_object.js)
/// then we try to layout child in its space. If everything is ok then we add
/// the result to its parent through $addHTML which will recompute the
/// available space in parent according to its layout property else we return
/// HTMLResult.Failure.
/// Before a failure some children may have been layed out: they've been saved
/// in [$extra].children and [$extra] has properties generator and failingNode
/// in order to save the state where we were before a failure.
/// This [$extra].children property is useful when a container has to be
/// splited. So if a container is unbreakable, we must delete its [$extra]
/// property before returning.

String _layout(XFAObject? node) {
  final layout = node?['layout'];
  return layout is String ? layout : '';
}

double? _num(Object? value) => value is num ? value.toDouble() : null;

double _clamp(double v, double min, double max) =>
    math.min(math.max(v, min), max);

XFAHtml _createLine(XFAObject node, List<Object?> children) {
  return <String, Object?>{
    'name': 'div',
    'attributes': <String, Object?>{
      'class': <String>[_layout(node) == 'lr-tb' ? 'xfaLr' : 'xfaRl'],
    },
    'children': children,
  };
}

XFAHtml? flushHTML(XFAObject node) {
  final extra = node.$extra;
  if (extra == null) {
    return null;
  }

  final attributes = extra.attributes;
  final children = extra.children;
  final html = <String, Object?>{
    'name': 'div',
    'attributes': attributes,
    'children': children,
  };

  final failingNode = extra.failingNode;
  if (failingNode != null) {
    final htmlFromFailing = failingNode.$flushHTML();
    if (htmlFromFailing != null) {
      if (_layout(node).endsWith('-tb')) {
        children.add(_createLine(node, <Object?>[htmlFromFailing]));
      } else {
        children.add(htmlFromFailing);
      }
    }
  }

  if (children.isEmpty) {
    return null;
  }

  return html;
}

void addHTML(XFAObject node, Object? html, List<double> bbox) {
  final extra = node.$extra!;
  final availableSpace = extra.availableSpace;

  final [x, y, w, h] = bbox;
  switch (_layout(node)) {
    case 'position':
      extra.width = math.max(extra.width, x + w);
      extra.height = math.max(extra.height, y + h);
      extra.children.add(html);
    case 'lr-tb':
    case 'rl-tb':
      var line = extra.line;
      if (line == null || extra.attempt == 1) {
        line = extra.line = _createLine(node, <Object?>[]);
        extra.children.add(line);
        extra.numberInLine = 0;
      }

      extra.numberInLine += 1;
      (line['children'] as List<Object?>).add(html);

      if (extra.attempt == 0) {
        // Add the element on the line
        extra.currentWidth += w;
        extra.height = math.max(extra.height, extra.prevHeight + h);
      } else {
        extra.currentWidth = w;
        extra.prevHeight = extra.height;
        extra.height += h;

        // The element has been added on a new line so switch to line mode now.
        extra.attempt = 0;
      }
      extra.width = math.max(extra.width, extra.currentWidth);
    case 'rl-row':
    case 'row':
      extra.children.add(html);
      extra.width += w;
      extra.height = math.max(extra.height, h);
      final height = measureToString(extra.height);
      for (final child in extra.children) {
        (((child as XFAHtml)['attributes'] as XFAHtml)['style']
            as XFAStyle)['height'] = height;
      }
    case 'table':
      extra.width = _clamp(w, extra.width, availableSpace!.width);
      extra.height += h;
      extra.children.add(html);
    case 'tb':
      // Even if the subform can possibly take all the available width,
      // we must compute the final width as it is in order to be able
      // for example to center the subform within its parent.
      extra.width = _clamp(w, extra.width, availableSpace!.width);
      extra.height += h;
      extra.children.add(html);
  }
}

XFAAvailableSpace? getAvailableSpace(XFAObject node) {
  final extra = node.$extra!;
  final availableSpace = extra.availableSpace;
  final margin = node['margin'];
  final marginV = margin is XFAObject
      ? _num(margin['topInset'])! + _num(margin['bottomInset'])!
      : 0.0;
  final marginH = margin is XFAObject
      ? _num(margin['leftInset'])! + _num(margin['rightInset'])!
      : 0.0;

  switch (_layout(node)) {
    case 'lr-tb':
    case 'rl-tb':
      if (extra.attempt == 0) {
        return (
          width: availableSpace!.width - marginH - extra.currentWidth,
          height: availableSpace.height - marginV - extra.prevHeight,
        );
      }
      return (
        width: availableSpace!.width - marginH,
        height: availableSpace.height - marginV - extra.height,
      );
    case 'rl-row':
    case 'row':
      final columnWidths = extra.columnWidths!;
      var width = 0.0;
      for (var i = extra.currentColumn; i < columnWidths.length; i++) {
        width += columnWidths[i];
      }
      return (width: width, height: availableSpace!.height - marginH);
    case 'table':
    case 'tb':
      return (
        width: availableSpace!.width - marginH,
        height: availableSpace.height - marginV - extra.height,
      );
    case 'position':
    default:
      return availableSpace;
  }
}

List<double> _getTransformedBBox(XFAObject node) {
  // Take into account rotation and anchor to get the real bounding box.
  var w = _num(node['w']) ?? double.nan;
  var h = _num(node['h']) ?? double.nan;
  var (centerX, centerY) = (0.0, 0.0);
  final anchorType = node['anchorType'];
  switch (anchorType is String ? anchorType : '') {
    case 'bottomCenter':
      (centerX, centerY) = (w / 2, h);
    case 'bottomLeft':
      (centerX, centerY) = (0, h);
    case 'bottomRight':
      (centerX, centerY) = (w, h);
    case 'middleCenter':
      (centerX, centerY) = (w / 2, h / 2);
    case 'middleLeft':
      (centerX, centerY) = (0, h / 2);
    case 'middleRight':
      (centerX, centerY) = (w, h / 2);
    case 'topCenter':
      (centerX, centerY) = (w / 2, 0);
    case 'topRight':
      (centerX, centerY) = (w, 0);
  }

  // Upstream leaves x and y undefined for other rotations: they become NaN.
  var (x, y) = (double.nan, double.nan);
  final rotate = node['rotate'];
  switch (rotate is num ? rotate : 0) {
    case 0:
      (x, y) = (-centerX, -centerY);
    case 90:
      (x, y) = (-centerY, centerX);
      (w, h) = (h, -w);
    case 180:
      (x, y) = (centerX, centerY);
      (w, h) = (-w, -h);
    case 270:
      (x, y) = (centerY, -centerX);
      (w, h) = (-h, w);
    default:
      break;
  }

  return [
    _num(node['x'])! + x + math.min(0, w),
    _num(node['y'])! + y + math.min(0, h),
    w.abs(),
    h.abs(),
  ];
}

/// `Math.round` (rounds half up).
double _round(double x) => (x + 0.5).floorToDouble();

/// Returning true means that the node will be layed out
/// else the layout will go to its next step (changing of line
/// in case of lr-tb or changing content area...).
bool checkDimensions(XFAObject node, XFAAvailableSpace space) {
  if (node.$getTemplateRoot().$extra!.firstUnsplittable == null) {
    return true;
  }

  if (node['w'] == 0 || node['h'] == 0) {
    return true;
  }

  const error = 2;
  final parent = node.$getSubformParent()!;
  final attempt = parent.$extra?.attempt ?? 0;

  final [_, y, w, h] = _getTransformedBBox(node);
  switch (_layout(parent)) {
    case 'lr-tb':
    case 'rl-tb':
      if (attempt == 0) {
        // Try to put an element in the line.

        if (!node.$getTemplateRoot().$extra!.noLayoutFailure) {
          if (node['h'] != '' && _round(h - space.height) > error) {
            // Not enough height.
            return false;
          }

          if (node['w'] != '') {
            if (_round(w - space.width) <= error) {
              return true;
            }
            if (parent.$extra!.numberInLine == 0) {
              return space.height > error;
            }

            return false;
          }

          return space.width > error;
        }

        // No layout failure.

        // Put the element on the line but we can fail
        // and then in the second step (next line) we'll accept.
        if (node['w'] != '') {
          return _round(w - space.width) <= error;
        }

        return space.width > error;
      }

      // Second attempt: try to put the element on the next line.

      if (node.$getTemplateRoot().$extra!.noLayoutFailure) {
        // We cannot fail.
        return true;
      }

      if (node['h'] != '' && _round(h - space.height) > error) {
        return false;
      }

      if (node['w'] == '' || _round(w - space.width) <= error) {
        return space.height > error;
      }

      if (parent.$isThereMoreWidth()) {
        return false;
      }

      return space.height > error;
    case 'table':
    case 'tb':
      if (node.$getTemplateRoot().$extra!.noLayoutFailure) {
        return true;
      }

      // If the node has a height then check if it's fine with available height.
      // If the node is breakable then we can return true.
      if (node['h'] != '' && !node.$isSplittable()) {
        return _round(h - space.height) <= error;
      }
      // Else wait and see: this node will be layed out itself
      // in the provided space and maybe a children won't fit.

      if (node['w'] == '' || _round(w - space.width) <= error) {
        return space.height > error;
      }

      if (parent.$isThereMoreWidth()) {
        return false;
      }

      return space.height > error;
    case 'position':
      if (node.$getTemplateRoot().$extra!.noLayoutFailure) {
        return true;
      }

      if (node['h'] == '' || _round(h + y - space.height) <= error) {
        return true;
      }

      final area = node.$getTemplateRoot().$extra!.currentContentArea!;
      return h + y > _num(area['h'])!;
    case 'rl-row':
    case 'row':
      if (node.$getTemplateRoot().$extra!.noLayoutFailure) {
        return true;
      }

      if (node['h'] != '') {
        return _round(h - space.height) <= error;
      }
      return true;
    default:
      // No layout, so accept everything.
      return true;
  }
}
