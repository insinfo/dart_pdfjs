// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

part of 'annotation.dart';

/// The color of an editor (an array of RGB components in `[0, 255]`).
List<int>? _editorColor(Object? color) =>
    color is List ? color.map((c) => (c as num).toInt()).toList() : null;

/// A list of numbers sent by an editor (an array or a typed array).
List<num> _editorNumbers(Object? value) =>
    value is List ? value.cast<num>() : const <num>[];

/// Appends the path of a drawing (`lines` or `outline` of the ink, highlight
/// and signature editors) to [appearanceBuffer]: the first point is at the
/// indices 4 and 5, then the curves are given by six numbers (a `NaN` first
/// number means a line).
void _appendDrawingPath(List<String> appearanceBuffer, List<num> outline) {
  appearanceBuffer.add(
    '${numberToString(outline[4])} ${numberToString(outline[5])} m',
  );
  for (var i = 6, ii = outline.length; i < ii; i += 6) {
    if (outline[i].isNaN) {
      appearanceBuffer.add(
        '${numberToString(outline[i + 4])} '
        '${numberToString(outline[i + 5])} l',
      );
    } else {
      appearanceBuffer.add(
        '${outline.sublist(i, i + 6).map(numberToString).join(' ')} c',
      );
    }
  }
}

class TextAnnotation extends MarkupAnnotation {
  TextAnnotation(AnnotationParams params) : super(params) {
    const defaultIconSize = 22; // px

    // No rotation for Text (see 12.5.6.4).
    data['noRotate'] = true;
    data['hasOwnCanvas'] = data['noRotate'];
    data['noHTML'] = false;

    final dict = params.dict;

    if (data['hasAppearance'] == true) {
      data['name'] = 'NoIcon';
    } else {
      final rect = data['rect'] as List<double>;
      rect[1] = rect[3] - defaultIconSize;
      rect[2] = rect[0] + defaultIconSize;
      final name = dict.get('Name');
      data['name'] =
          dict.has('Name') ? (name is Name ? name.name : null) : 'Note';
    }

    if (dict.has('State')) {
      final state = dict.get('State');
      final stateModel = dict.get('StateModel');
      data['state'] = _truthy(state) ? state : null;
      data['stateModel'] = _truthy(stateModel) ? stateModel : null;
    } else {
      data['state'] = null;
      data['stateModel'] = null;
    }
  }
}

class LinkAnnotation extends Annotation {
  LinkAnnotation(AnnotationParams params) : super(params) {
    final dict = params.dict;
    final annotationGlobals = params.annotationGlobals;

    // A link is never rendered on the main canvas so we must render its HTML
    // version.
    data['noHTML'] = false;

    final quadPoints = getQuadPoints(dict, rectangle);
    if (quadPoints != null) {
      data['quadPoints'] = quadPoints;
    }

    // The color entry for a link annotation is the color of the border.
    data['borderColor'] ??= data['color'];

    Catalog.parseDestDictionary(
      destDict: dict,
      resultObj: data,
      docBaseUrl: annotationGlobals.baseUrl,
      docAttachments: annotationGlobals.attachments,
    );
  }

  @override
  bool get overlaysTextContent => true;
}

class PopupAnnotation extends Annotation {
  PopupAnnotation(AnnotationParams params) : super(params) {
    final dict = params.dict;

    // A pop-up is never rendered on the main canvas so we must render its HTML
    // version.
    data['noHTML'] = false;

    if (width == 0 || height == 0) {
      data['rect'] = null;
    }

    var parentItem = dict.get('Parent');
    if (!_truthy(parentItem)) {
      warn('Popup annotation has a missing or invalid parent annotation.');
      return;
    }
    var parent = parentItem as Dict;
    data['parentRect'] = lookupNormalRect(parent.getArray('Rect'), null);
    final creationDate = parent.get('CreationDate');
    data['creationDate'] = _truthy(creationDate) ? creationDate : '';

    final rt = parent.get('RT');
    if (isName(rt, AnnotationReplyType.group)) {
      // Subordinate annotations in a group should inherit
      // the group attributes from the primary annotation.
      parentItem = parent.get('IRT');
      parent = parentItem as Dict;
    }

    if (!parent.has('M')) {
      data['modificationDate'] = null;
    } else {
      setModificationDate(parent.get('M'));
      data['modificationDate'] = modificationDate;
    }

    if (!parent.has('C')) {
      // Fall back to the default background color.
      data['color'] = null;
    } else {
      setColor(parent.getArray('C'));
      data['color'] = color;
    }

    // If the Popup annotation is not viewable, but the parent annotation is,
    // that is most likely a bug. Fallback to inherit the flags from the parent
    // annotation (this is consistent with the behaviour in Adobe Reader).
    if (!viewable) {
      final parentFlags = parent.get('F');
      if (_isViewable(_toInteger(parentFlags) ?? 0)) {
        setFlags(parentFlags);
      }
    }

    setTitle(parent.get('T'));
    data['titleObj'] = _title;

    setContents(parent.get('Contents'));
    data['contentsObj'] = _contents;

    if (parent.has('RC')) {
      data['richText'] = _richText(parent.get('RC'));
    }

    data['open'] = _truthy(dict.get('Open'));
  }

  static Dict createNewDict(
    Map<String, dynamic> annotation,
    dynamic xref, {
    Ref? apRef,
    BaseStream? ap,
  }) {
    final oldAnnotation = annotation['oldAnnotation'];
    final rect = annotation['rect'];
    final parent = annotation['parent'];
    final popup = oldAnnotation is Dict ? oldAnnotation : Dict(xref);
    popup.setIfNotExists('Type', Name.get('Annot'));
    popup.setIfNotExists('Subtype', Name.get('Popup'));
    popup.setIfNotExists('Open', false);
    popup.setIfArray('Rect', rect);
    popup.set('Parent', parent);

    return popup;
  }

  static Future<BaseStream?> createNewAppearanceStream(
    Map<String, dynamic> annotation,
    dynamic xref,
    NewAnnotationParams params,
  ) async {
    return null;
  }
}

class FreeTextAnnotation extends MarkupAnnotation {
  FreeTextAnnotation(AnnotationParams params) : super(params) {
    // It uses its own canvas in order to be hidden if edited.
    // But if it has the noHTML flag, it means that we don't want to be able
    // to modify it so we can just draw it on the main canvas.
    data['hasOwnCanvas'] = data['noRotate'];
    data['isEditable'] = data['noHTML'] != true;
    // We want to be able to add mouse listeners to the annotation.
    data['noHTML'] = false;

    final annotationGlobals = params.annotationGlobals;
    final xref = params.xref;
    setDefaultAppearance(params);
    _hasAppearance = appearance != null;

    final defaultAppearanceData = _defaultAppearanceData!;
    if (_hasAppearance) {
      final result = parseAppearanceStream(
        appearance!,
        xref,
        annotationGlobals.globalColorSpaceCache,
      );
      defaultAppearanceData.fontColor = result.fontColor;
      defaultAppearanceData.fontSize =
          result.fontSize != 0 ? result.fontSize : 10;
      _syncDefaultAppearanceData();
    } else {
      if (defaultAppearanceData.fontSize == 0) {
        defaultAppearanceData.fontSize = 10;
      }
      _syncDefaultAppearanceData();
      final fontColor = defaultAppearanceData.fontColor;
      final fontSize = defaultAppearanceData.fontSize;
      final contents = _contents['str']!;
      if (contents.isNotEmpty) {
        data['textContent'] = contents
            .split(_newLineRegExp)
            .map((line) => line.trimRight())
            .toList();
        final info =
            FakeUnicodeFont.getFirstPositionInfo(rectangle, rotation, fontSize);
        data['textPosition'] =
            _transformPoint(info.coords, info.bbox, info.matrix);
      }
      if (_isOffscreenCanvasSupported) {
        final strokeAlpha = params.dict.get('CA');
        final fakeUnicodeFont = FakeUnicodeFont(xref, 'sans-serif');
        final appearance = fakeUnicodeFont.createAppearance(
          contents,
          rectangle,
          rotation,
          fontSize,
          fontColor,
          strokeAlpha,
        );
        this.appearance = appearance;
        _streams.add(appearance);
      } else {
        warn(
          'FreeTextAnnotation: OffscreenCanvas is not supported, annotation '
          'may not render correctly.',
        );
      }
    }
  }

  bool _hasAppearance = false;

  @override
  bool get hasTextContent => _hasAppearance;

  static const _NewAnnotationType _newType = _NewAnnotationType(
    createNewDict: createNewDict,
    createNewAppearanceStream: createNewAppearanceStream,
    create: FreeTextAnnotation.new,
  );

  static Future<List<Map<String, dynamic>>> createNewAnnotation(
    dynamic xref,
    Map<String, dynamic> annotation,
    RefSetCache changes,
    NewAnnotationParams params,
  ) =>
      MarkupAnnotation._createNewAnnotation(
        _newType,
        xref,
        annotation,
        changes,
        params,
      );

  static Future<MarkupAnnotation> createNewPrintAnnotation(
    AnnotationGlobals annotationGlobals,
    dynamic xref,
    Map<String, dynamic> annotation,
    NewAnnotationParams params,
  ) =>
      MarkupAnnotation._createNewPrintAnnotation(
        _newType,
        annotationGlobals,
        xref,
        annotation,
        params,
      );

  static Dict createNewDict(
    Map<String, dynamic> annotation,
    dynamic xref, {
    Ref? apRef,
    BaseStream? ap,
  }) {
    final color = _editorColor(annotation['color']);
    final date = annotation['date'];
    final fontSize = annotation['fontSize'];
    final oldAnnotation = annotation['oldAnnotation'];
    final rect = annotation['rect'];
    final rotation = annotation['rotation'];
    final user = annotation['user'];
    final value = annotation['value'];
    final freetext = oldAnnotation is Dict ? oldAnnotation : Dict(xref);
    freetext.setIfNotExists('Type', Name.get('Annot'));
    freetext.setIfNotExists('Subtype', Name.get('FreeText'));
    freetext.set(
      oldAnnotation is Dict ? 'M' : 'CreationDate',
      'D:${_modificationDate(date)}',
    );
    if (oldAnnotation is Dict) {
      // TODO: We should try to generate a new RC from the content we've.
      // For now we can just remove it to avoid any issues.
      freetext.delete('RC');
    }
    freetext.setIfArray('Rect', rect);
    final da = '/Helv ${_js(fontSize)} Tf '
        '${getPdfColor(color ?? const <int>[0, 0, 0], /* isFill */ true)}';
    freetext.set('DA', da);
    freetext.setIfDefined('Contents', stringToAsciiOrUTF16BE(value as String?));
    freetext.setIfNotExists('F', 4);
    freetext.setIfNotExists('Border', <num>[0, 0, 0]);
    freetext.setIfNumber('Rotate', rotation);
    freetext.setIfDefined('T', stringToAsciiOrUTF16BE(user as String?));

    if (apRef != null || ap != null) {
      final n = Dict(xref);
      freetext.set('AP', n);
      n.set('N', apRef ?? ap);
    }

    return freetext;
  }

  static Future<BaseStream?> createNewAppearanceStream(
    Map<String, dynamic> annotation,
    dynamic xref,
    NewAnnotationParams params,
  ) async {
    final baseFontRef = params.baseFontRef;
    final evaluator = params.evaluator!;
    final task = params.task;
    final color = _editorColor(annotation['color']);
    if (color == null) {
      return null;
    }
    final fontSize = annotation['fontSize'] as num;
    final rect = _editorNumbers(annotation['rect']);
    final rotation = _toInteger(annotation['rotation']) ?? 0;
    final value = annotation['value'] as String;

    final resources = Dict(xref);
    final font = Dict(xref);

    if (baseFontRef != null) {
      font.set('Helv', baseFontRef);
    } else {
      final baseFont = Dict(xref);
      baseFont.setIfName('BaseFont', 'Helvetica');
      baseFont.setIfName('Type', 'Font');
      baseFont.setIfName('Subtype', 'Type1');
      baseFont.setIfName('Encoding', 'WinAnsiEncoding');
      font.set('Helv', baseFont);
    }
    resources.set('Font', font);

    final helv = await WidgetAnnotation._getFontData(
      evaluator,
      task,
      DefaultAppearanceResult(fontName: 'Helv', fontSize: fontSize.toDouble()),
      resources,
    );

    final x1 = rect[0], y1 = rect[1], x2 = rect[2], y2 = rect[3];
    var w = x2 - x1;
    var h = y2 - y1;

    if (rotation % 180 != 0) {
      (w, h) = (h, w);
    }

    final lines = value.split('\n');
    final scale = fontSize / 1000;
    var totalWidth = double.negativeInfinity;
    final encodedLines = <String>[];
    for (var line in lines) {
      final encoded = _encodeString(helv, line);
      if (encoded.length > 1) {
        // The font doesn't contain all the chars.
        return null;
      }
      line = encoded.join('');
      encodedLines.add(line);
      var lineWidth = 0.0;
      final glyphs = _charsToGlyphs(helv, line);
      for (final glyph in glyphs) {
        lineWidth += glyph.width * scale;
      }
      totalWidth = math.max(totalWidth, lineWidth);
    }

    num hscale = 1;
    if (totalWidth > w) {
      hscale = w / totalWidth;
    }
    num vscale = 1;
    final lineHeight = lineFactor * fontSize;
    final lineAscent = (lineFactor - lineDescentFactor) * fontSize;
    final totalHeight = lineHeight * lines.length;
    if (totalHeight > h) {
      vscale = h / totalHeight;
    }
    final fscale = math.min(hscale, vscale);
    final newFontSize = fontSize * fscale;
    List<num> firstPoint, clipBox, matrix;
    switch (rotation) {
      case 0:
        matrix = <num>[1, 0, 0, 1];
        clipBox = <num>[rect[0], rect[1], w, h];
        firstPoint = <num>[rect[0], rect[3] - lineAscent];
        break;
      case 90:
        matrix = <num>[0, 1, -1, 0];
        clipBox = <num>[rect[1], -rect[2], w, h];
        firstPoint = <num>[rect[1], -rect[0] - lineAscent];
        break;
      case 180:
        matrix = <num>[-1, 0, 0, -1];
        clipBox = <num>[-rect[2], -rect[3], w, h];
        firstPoint = <num>[-rect[2], -rect[1] - lineAscent];
        break;
      case 270:
        matrix = <num>[0, -1, 1, 0];
        clipBox = <num>[-rect[3], rect[0], w, h];
        firstPoint = <num>[-rect[3], rect[2] - lineAscent];
        break;
      default:
        throw FormatError('Invalid rotation: $rotation');
    }

    final buffer = <String>[
      'q',
      '${matrix.map(_js).join(' ')} 0 0 cm',
      '${clipBox.map(_js).join(' ')} re W n',
      'BT',
      getPdfColor(color, /* isFill */ true),
      '0 Tc /Helv ${numberToString(newFontSize)} Tf',
    ];

    buffer.add(
      '${firstPoint.map(_js).join(' ')} Td '
      '(${escapeString(encodedLines[0])}) Tj',
    );
    final vShift = numberToString(lineHeight);
    for (var i = 1, ii = encodedLines.length; i < ii; i++) {
      final line = encodedLines[i];
      buffer.add('0 -$vShift Td (${escapeString(line)}) Tj');
    }
    buffer.addAll(<String>['ET', 'Q']);
    final appearance = buffer.join('\n');

    final appearanceStreamDict = Dict(xref);
    appearanceStreamDict.set('FormType', 1);
    appearanceStreamDict.setIfName('Subtype', 'Form');
    appearanceStreamDict.setIfName('Type', 'XObject');
    appearanceStreamDict.set('BBox', rect);
    appearanceStreamDict.set('Resources', resources);
    appearanceStreamDict.set('Matrix', <num>[1, 0, 0, 1, -rect[0], -rect[1]]);

    final ap = StringStream(appearance);
    ap.dict = appearanceStreamDict;

    return ap;
  }
}

class LineAnnotation extends MarkupAnnotation {
  LineAnnotation(AnnotationParams params) : super(params) {
    final dict = params.dict;
    final xref = params.xref;
    data['hasOwnCanvas'] = data['noRotate'];
    data['noHTML'] = false;

    final lineCoordinates =
        (lookupRect(dict.getArray('L'), null) as List?)?.cast<num>() ??
            const <num>[0, 0, 0, 0];
    final normalizedCoordinates = Util.normalizeRect(lineCoordinates);
    data['lineCoordinates'] = normalizedCoordinates;

    setLineEndings(dict.getArray('LE'));
    data['lineEndings'] = lineEndings;

    if (appearance == null) {
      // The default stroke color is black.
      final strokeColor = getPdfColorArray(color, const <double>[0, 0, 0]);
      final strokeAlpha = dict.get('CA');

      final interiorColor = getRgbColor(dict.getArray('IC'), null);
      // The default fill color is transparent. Setting the fill colour is
      // necessary if/when we want to add support for non-default line endings.
      final fillColor = getPdfColorArray(interiorColor);
      final fillAlpha = fillColor != null ? strokeAlpha : null;

      final borderWidth = _truthy(borderStyle.width) ? borderStyle.width : 1,
          borderAdjust = 2 * borderWidth;

      // If the /Rect-entry is empty/wrong, create a fallback rectangle so that
      // we get similar rendering/highlighting behaviour as in Adobe Reader.
      final bbox = <double>[
        (normalizedCoordinates[0] - borderAdjust).toDouble(),
        (normalizedCoordinates[1] - borderAdjust).toDouble(),
        (normalizedCoordinates[2] + borderAdjust).toDouble(),
        (normalizedCoordinates[3] + borderAdjust).toDouble(),
      ];
      if (Util.intersect(rectangle, bbox) == null) {
        rectangle = bbox;
      }

      _setDefaultAppearance(
        xref: xref,
        extra: '${_js(borderWidth)} w',
        strokeColor: strokeColor,
        fillColor: fillColor,
        strokeAlpha: strokeAlpha,
        fillAlpha: fillAlpha,
        pointsCallback: (buffer, points) {
          buffer.addAll(<String>[
            '${_js(lineCoordinates[0])} ${_js(lineCoordinates[1])} m',
            '${_js(lineCoordinates[2])} ${_js(lineCoordinates[3])} l',
            'S',
          ]);
          return <num>[
            points[0] - borderWidth,
            points[7] - borderWidth,
            points[2] + borderWidth,
            points[3] + borderWidth,
          ];
        },
      );
    }
  }
}

class SquareAnnotation extends MarkupAnnotation {
  SquareAnnotation(AnnotationParams params) : super(params) {
    final dict = params.dict;
    final xref = params.xref;
    data['hasOwnCanvas'] = data['noRotate'];
    data['noHTML'] = false;

    if (appearance == null) {
      // The default stroke color is black.
      final strokeColor = getPdfColorArray(color, const <double>[0, 0, 0]);
      final strokeAlpha = dict.get('CA');

      final interiorColor = getRgbColor(dict.getArray('IC'), null);
      // The default fill color is transparent.
      final fillColor = getPdfColorArray(interiorColor);
      final fillAlpha = fillColor != null ? strokeAlpha : null;

      if (borderStyle.width == 0 && fillColor == null) {
        // Prevent rendering a "hairline" border (fixes issue14164.pdf).
        return;
      }

      _setDefaultAppearance(
        xref: xref,
        extra: '${_js(borderStyle.width)} w',
        strokeColor: strokeColor,
        fillColor: fillColor,
        strokeAlpha: strokeAlpha,
        fillAlpha: fillAlpha,
        pointsCallback: (buffer, points) {
          final x = points[4] + borderStyle.width / 2;
          final y = points[5] + borderStyle.width / 2;
          final width = points[6] - points[4] - borderStyle.width;
          final height = points[3] - points[7] - borderStyle.width;
          buffer.add('${_js(x)} ${_js(y)} ${_js(width)} ${_js(height)} re');
          if (fillColor != null) {
            buffer.add('B');
          } else {
            buffer.add('S');
          }
          return <num>[points[0], points[7], points[2], points[3]];
        },
      );
    }
  }
}

class CircleAnnotation extends MarkupAnnotation {
  CircleAnnotation(AnnotationParams params) : super(params) {
    final dict = params.dict;
    final xref = params.xref;

    if (appearance == null) {
      // The default stroke color is black.
      final strokeColor = getPdfColorArray(color, const <double>[0, 0, 0]);
      final strokeAlpha = dict.get('CA');

      final interiorColor = getRgbColor(dict.getArray('IC'), null);
      // The default fill color is transparent.
      final fillColor = getPdfColorArray(interiorColor);
      final fillAlpha = fillColor != null ? strokeAlpha : null;

      if (borderStyle.width == 0 && fillColor == null) {
        // Prevent rendering a "hairline" border (fixes issue14164.pdf).
        return;
      }

      // Circles are approximated by Bézier curves with four segments since
      // there is no circle primitive in the PDF specification. For the control
      // points distance, see https://stackoverflow.com/a/27863181.
      final controlPointsDistance = (4 / 3) * math.tan(math.pi / (2 * 4));

      _setDefaultAppearance(
        xref: xref,
        extra: '${_js(borderStyle.width)} w',
        strokeColor: strokeColor,
        fillColor: fillColor,
        strokeAlpha: strokeAlpha,
        fillAlpha: fillAlpha,
        pointsCallback: (buffer, points) {
          final x0 = points[0] + borderStyle.width / 2;
          final y0 = points[1] - borderStyle.width / 2;
          final x1 = points[6] - borderStyle.width / 2;
          final y1 = points[7] + borderStyle.width / 2;
          final xMid = x0 + (x1 - x0) / 2;
          final yMid = y0 + (y1 - y0) / 2;
          final xOffset = ((x1 - x0) / 2) * controlPointsDistance;
          final yOffset = ((y1 - y0) / 2) * controlPointsDistance;

          buffer.addAll(<String>[
            '${_js(xMid)} ${_js(y1)} m',
            '${_js(xMid + xOffset)} ${_js(y1)} ${_js(x1)} '
                '${_js(yMid + yOffset)} ${_js(x1)} ${_js(yMid)} c',
            '${_js(x1)} ${_js(yMid - yOffset)} ${_js(xMid + xOffset)} '
                '${_js(y0)} ${_js(xMid)} ${_js(y0)} c',
            '${_js(xMid - xOffset)} ${_js(y0)} ${_js(x0)} '
                '${_js(yMid - yOffset)} ${_js(x0)} ${_js(yMid)} c',
            '${_js(x0)} ${_js(yMid + yOffset)} ${_js(xMid - xOffset)} '
                '${_js(y1)} ${_js(xMid)} ${_js(y1)} c',
            'h',
          ]);
          if (fillColor != null) {
            buffer.add('B');
          } else {
            buffer.add('S');
          }
          return <num>[points[0], points[7], points[2], points[3]];
        },
      );
    }
  }
}

class PolylineAnnotation extends MarkupAnnotation {
  PolylineAnnotation(AnnotationParams params) : super(params) {
    final dict = params.dict;
    final xref = params.xref;
    data['hasOwnCanvas'] = data['noRotate'];
    data['noHTML'] = false;
    data['vertices'] = null;

    if (this is! PolygonAnnotation) {
      // Only meaningful for polyline annotations.
      setLineEndings(dict.getArray('LE'));
      data['lineEndings'] = lineEndings;
    }

    // The vertices array is an array of numbers representing the alternating
    // horizontal and vertical coordinates, respectively, of each vertex.
    // Convert this to an array of objects with x and y coordinates.
    final rawVertices = dict.getArray('Vertices');
    if (!isNumberArray(rawVertices, null)) {
      return;
    }
    final vertices = Float32List.fromList(
      (rawVertices as List).map((v) => (v as num).toDouble()).toList(),
    );
    data['vertices'] = vertices;

    if (appearance == null) {
      // The default stroke color is black.
      final strokeColor = getPdfColorArray(color, const <double>[0, 0, 0])!;
      final strokeAlpha = dict.get('CA');

      final interiorColor = getRgbColor(dict.getArray('IC'), null);
      final fillColor =
          interiorColor != null ? getPdfColorArray(interiorColor) : null;

      String operator;
      if (fillColor != null) {
        if (color != null) {
          var same = true;
          for (var i = 0; i < fillColor.length; i++) {
            if (i >= strokeColor.length || fillColor[i] != strokeColor[i]) {
              same = false;
              break;
            }
          }
          operator = same ? 'f' : 'B';
        } else {
          operator = 'f';
        }
      } else {
        operator = 'S';
      }

      final borderWidth = _truthy(borderStyle.width) ? borderStyle.width : 1,
          borderAdjust = 2 * borderWidth;

      // If the /Rect-entry is empty/wrong, create a fallback rectangle so that
      // we get similar rendering/highlighting behaviour as in Adobe Reader.
      final bbox = List<double>.of(bboxInit);
      for (var i = 0, ii = vertices.length; i < ii; i += 2) {
        Util.rectBoundingBox(
          vertices[i] - borderAdjust,
          vertices[i + 1] - borderAdjust,
          vertices[i] + borderAdjust,
          vertices[i + 1] + borderAdjust,
          bbox,
        );
      }
      if (Util.intersect(rectangle, bbox) == null) {
        rectangle = bbox;
      }

      _setDefaultAppearance(
        xref: xref,
        extra: '${_js(borderWidth)} w',
        strokeColor: strokeColor,
        strokeAlpha: strokeAlpha,
        fillColor: fillColor,
        fillAlpha: fillColor != null ? strokeAlpha : null,
        pointsCallback: (buffer, points) {
          for (var i = 0, ii = vertices.length; i < ii; i += 2) {
            buffer.add(
              '${_js(vertices[i])} ${_js(vertices[i + 1])} '
              '${i == 0 ? 'm' : 'l'}',
            );
          }
          buffer.add(operator);
          return <num>[points[0], points[7], points[2], points[3]];
        },
      );
    }
  }
}

// Polygons are specific forms of polylines, so reuse their logic.
class PolygonAnnotation extends PolylineAnnotation {
  PolygonAnnotation(super.params);
}

class CaretAnnotation extends MarkupAnnotation {
  CaretAnnotation(super.params);
}

class InkAnnotation extends MarkupAnnotation {
  InkAnnotation(AnnotationParams params) : super(params) {
    data['hasOwnCanvas'] = data['noRotate'];
    data['noHTML'] = false;

    final dict = params.dict;
    final xref = params.xref;
    final inkLists = <Float32List>[];
    data['inkLists'] = inkLists;
    data['isEditable'] = data['noHTML'] != true;
    // We want to be able to add mouse listeners to the annotation.
    data['noHTML'] = false;
    final opacity = dict.get('CA');
    data['opacity'] = _truthy(opacity) ? opacity : 1;

    final rawInkLists = dict.getArray('InkList');
    if (rawInkLists is! List) {
      return;
    }
    for (var i = 0, ii = rawInkLists.length; i < ii; ++i) {
      // The raw ink lists array contains arrays of numbers representing
      // the alternating horizontal and vertical coordinates, respectively,
      // of each vertex. Convert this to an array of objects with x and y
      // coordinates.
      final rawInkList = rawInkLists[i];
      if (rawInkList is! List) {
        continue;
      }
      final inkList = Float32List(rawInkList.length);
      inkLists.add(inkList);
      for (var j = 0, jj = rawInkList.length; j < jj; j += 2) {
        final x = xref.fetchIfRef(rawInkList[j]),
            y = j + 1 < jj ? xref.fetchIfRef(rawInkList[j + 1]) : null;
        if (x is num && y is num) {
          inkList[j] = x.toDouble();
          inkList[j + 1] = y.toDouble();
        }
      }
    }

    if (appearance == null) {
      // The default stroke color is black.
      final strokeColor = getPdfColorArray(color, const <double>[0, 0, 0]);
      final strokeAlpha = dict.get('CA');

      final borderWidth = _truthy(borderStyle.width) ? borderStyle.width : 1,
          borderAdjust = 2 * borderWidth;

      // If the /Rect-entry is empty/wrong, create a fallback rectangle so that
      // we get similar rendering/highlighting behaviour as in Adobe Reader.
      final bbox = List<double>.of(bboxInit);
      for (final inkList in inkLists) {
        for (var i = 0, ii = inkList.length; i < ii; i += 2) {
          Util.rectBoundingBox(
            inkList[i] - borderAdjust,
            inkList[i + 1] - borderAdjust,
            inkList[i] + borderAdjust,
            inkList[i + 1] + borderAdjust,
            bbox,
          );
        }
      }
      if (Util.intersect(rectangle, bbox) == null) {
        rectangle = bbox;
      }

      _setDefaultAppearance(
        xref: xref,
        extra: '${_js(borderWidth)} w',
        strokeColor: strokeColor,
        strokeAlpha: strokeAlpha,
        pointsCallback: (buffer, points) {
          // According to the specification, see "12.5.6.13 Ink Annotations":
          //   When drawn, the points shall be connected by straight lines or
          //   curves in an implementation-dependent way.
          // In order to simplify things, we utilize straight lines for now.
          for (final inkList in inkLists) {
            for (var i = 0, ii = inkList.length; i < ii; i += 2) {
              buffer.add(
                '${_js(inkList[i])} ${_js(inkList[i + 1])} '
                '${i == 0 ? 'm' : 'l'}',
              );
            }
            buffer.add('S');
          }
          return <num>[points[0], points[7], points[2], points[3]];
        },
      );
    }
  }

  static const _NewAnnotationType _newType = _NewAnnotationType(
    createNewDict: createNewDict,
    createNewAppearanceStream: createNewAppearanceStream,
    create: InkAnnotation.new,
  );

  static Future<List<Map<String, dynamic>>> createNewAnnotation(
    dynamic xref,
    Map<String, dynamic> annotation,
    RefSetCache changes,
    NewAnnotationParams params,
  ) =>
      MarkupAnnotation._createNewAnnotation(
        _newType,
        xref,
        annotation,
        changes,
        params,
      );

  static Future<MarkupAnnotation> createNewPrintAnnotation(
    AnnotationGlobals annotationGlobals,
    dynamic xref,
    Map<String, dynamic> annotation,
    NewAnnotationParams params,
  ) =>
      MarkupAnnotation._createNewPrintAnnotation(
        _newType,
        annotationGlobals,
        xref,
        annotation,
        params,
      );

  static Dict createNewDict(
    Map<String, dynamic> annotation,
    dynamic xref, {
    Ref? apRef,
    BaseStream? ap,
  }) {
    final oldAnnotation = annotation['oldAnnotation'];
    final color = _editorColor(annotation['color']);
    final date = annotation['date'];
    final opacity = annotation['opacity'];
    final paths = annotation['paths'];
    final outlines = annotation['outlines'];
    final rect = annotation['rect'];
    final rotation = annotation['rotation'];
    final thickness = annotation['thickness'];
    final user = annotation['user'];
    final ink = oldAnnotation is Dict ? oldAnnotation : Dict(xref);
    ink.setIfNotExists('Type', Name.get('Annot'));
    ink.setIfNotExists('Subtype', Name.get('Ink'));
    ink.set(
      oldAnnotation is Dict ? 'M' : 'CreationDate',
      'D:${_modificationDate(date)}',
    );
    ink.setIfArray('Rect', rect);
    ink.setIfArray(
      'InkList',
      (outlines is Map ? outlines['points'] : null) ??
          (paths is Map ? paths['points'] : null),
    );
    ink.setIfNotExists('F', 4);
    ink.setIfNumber('Rotate', rotation);
    ink.setIfDefined('T', stringToAsciiOrUTF16BE(user as String?));

    if (outlines != null) {
      // Free highlight.
      // There's nothing about this in the spec, but it's used when highlighting
      // in Edge's viewer. Acrobat takes into account this parameter to indicate
      // that the Ink is used for highlighting.
      ink.setIfName('IT', 'InkHighlight');
    }

    // Line thickness.
    if (thickness is num && thickness > 0) {
      final bs = Dict(xref);
      ink.set('BS', bs);
      bs.set('W', thickness);
    }

    // Color.
    ink.setIfArray('C', getPdfColorArray(color));

    // Opacity.
    ink.setIfNumber('CA', opacity);

    if (ap != null || apRef != null) {
      final n = Dict(xref);
      ink.set('AP', n);
      n.set('N', apRef ?? ap);
    }

    return ink;
  }

  static Future<BaseStream?> createNewAppearanceStream(
    Map<String, dynamic> annotation,
    dynamic xref,
    NewAnnotationParams params,
  ) async {
    if (annotation['outlines'] != null) {
      return createNewAppearanceStreamForHighlight(annotation, xref, params);
    }
    final color = _editorColor(annotation['color']);
    final rect = annotation['rect'];
    final thickness = annotation['thickness'];
    final opacity = annotation['opacity'];
    if (color == null) {
      return null;
    }
    final paths = annotation['paths'] as Map;

    final appearanceBuffer = <String>[
      '${_js(thickness)} w 1 J 1 j',
      getPdfColor(color, /* isFill */ false),
    ];

    if (opacity != 1) {
      appearanceBuffer.add('/R0 gs');
    }

    for (final line in paths['lines'] as List) {
      final outline = _editorNumbers(line);
      _appendDrawingPath(appearanceBuffer, outline);
      if (outline.length == 6) {
        appearanceBuffer.add(
          '${numberToString(outline[4])} ${numberToString(outline[5])} l',
        );
      }
    }
    appearanceBuffer.add('S');

    final appearance = appearanceBuffer.join('\n');

    final appearanceStreamDict = Dict(xref);
    appearanceStreamDict.set('FormType', 1);
    appearanceStreamDict.setIfName('Subtype', 'Form');
    appearanceStreamDict.setIfName('Type', 'XObject');
    appearanceStreamDict.set('BBox', rect);
    appearanceStreamDict.set('Length', appearance.length);

    if (opacity != 1) {
      final resources = Dict(xref);
      final extGState = Dict(xref);
      final r0 = Dict(xref);
      r0.set('CA', opacity);
      r0.setIfName('Type', 'ExtGState');
      extGState.set('R0', r0);
      resources.set('ExtGState', extGState);
      appearanceStreamDict.set('Resources', resources);
    }

    final ap = StringStream(appearance);
    ap.dict = appearanceStreamDict;

    return ap;
  }

  static Future<BaseStream?> createNewAppearanceStreamForHighlight(
    Map<String, dynamic> annotation,
    dynamic xref,
    NewAnnotationParams params,
  ) async {
    final color = _editorColor(annotation['color']);
    final rect = annotation['rect'];
    final opacity = annotation['opacity'];
    if (color == null) {
      return null;
    }
    final outline = _editorNumbers((annotation['outlines'] as Map)['outline']);
    final appearanceBuffer = <String>[
      getPdfColor(color, /* isFill */ true),
      '/R0 gs',
    ];

    _appendDrawingPath(appearanceBuffer, outline);
    appearanceBuffer.add('h f');
    final appearance = appearanceBuffer.join('\n');

    final appearanceStreamDict = Dict(xref);
    appearanceStreamDict.set('FormType', 1);
    appearanceStreamDict.setIfName('Subtype', 'Form');
    appearanceStreamDict.setIfName('Type', 'XObject');
    appearanceStreamDict.set('BBox', rect);
    appearanceStreamDict.set('Length', appearance.length);

    final resources = Dict(xref);
    final extGState = Dict(xref);
    resources.set('ExtGState', extGState);
    appearanceStreamDict.set('Resources', resources);
    final r0 = Dict(xref);
    extGState.set('R0', r0);
    r0.setIfName('BM', 'Multiply');

    if (opacity != 1) {
      r0.set('ca', opacity);
      r0.setIfName('Type', 'ExtGState');
    }

    final ap = StringStream(appearance);
    ap.dict = appearanceStreamDict;

    return ap;
  }
}

class HighlightAnnotation extends MarkupAnnotation {
  HighlightAnnotation(AnnotationParams params) : super(params) {
    final dict = params.dict;
    final xref = params.xref;
    data['isEditable'] = data['noHTML'] != true;
    // We want to be able to add mouse listeners to the annotation.
    data['noHTML'] = false;
    final opacity = dict.get('CA');
    data['opacity'] = _truthy(opacity) ? opacity : 1;

    final quadPoints = getQuadPoints(dict, null);
    data['quadPoints'] = quadPoints;
    if (quadPoints != null) {
      final resources = (appearance?.dict as Dict?)?.get('Resources');

      if (appearance == null ||
          !(resources is Dict && resources.has('ExtGState'))) {
        if (appearance != null) {
          // Workaround for cases where there's no /ExtGState-entry directly
          // available, e.g. when the appearance stream contains a /XObject of
          // the /Form-type, since that causes the highlighting to completely
          // obscure the PDF content below it (fixes issue13242.pdf).
          warn('HighlightAnnotation - ignoring built-in appearance stream.');
        }
        // Default color is yellow in Acrobat Reader
        final fillColor = getPdfColorArray(color, const <double>[1, 1, 0]);
        final fillAlpha = dict.get('CA');

        _setDefaultAppearance(
          xref: xref,
          fillColor: fillColor,
          blendMode: 'Multiply',
          fillAlpha: fillAlpha,
          pointsCallback: (buffer, points) {
            buffer.addAll(<String>[
              '${_js(points[0])} ${_js(points[1])} m',
              '${_js(points[2])} ${_js(points[3])} l',
              '${_js(points[6])} ${_js(points[7])} l',
              '${_js(points[4])} ${_js(points[5])} l',
              'f',
            ]);
            return <num>[points[0], points[7], points[2], points[3]];
          },
        );
      }
    } else {
      data['popupRef'] = null;
    }
  }

  @override
  bool get overlaysTextContent => true;

  static const _NewAnnotationType _newType = _NewAnnotationType(
    createNewDict: createNewDict,
    createNewAppearanceStream: createNewAppearanceStream,
    create: HighlightAnnotation.new,
  );

  static Future<List<Map<String, dynamic>>> createNewAnnotation(
    dynamic xref,
    Map<String, dynamic> annotation,
    RefSetCache changes,
    NewAnnotationParams params,
  ) =>
      MarkupAnnotation._createNewAnnotation(
        _newType,
        xref,
        annotation,
        changes,
        params,
      );

  static Future<MarkupAnnotation> createNewPrintAnnotation(
    AnnotationGlobals annotationGlobals,
    dynamic xref,
    Map<String, dynamic> annotation,
    NewAnnotationParams params,
  ) =>
      MarkupAnnotation._createNewPrintAnnotation(
        _newType,
        annotationGlobals,
        xref,
        annotation,
        params,
      );

  static Dict createNewDict(
    Map<String, dynamic> annotation,
    dynamic xref, {
    Ref? apRef,
    BaseStream? ap,
  }) {
    final color = _editorColor(annotation['color']);
    final date = annotation['date'];
    final oldAnnotation = annotation['oldAnnotation'];
    final opacity = annotation['opacity'];
    final rect = annotation['rect'];
    final rotation = annotation['rotation'];
    final user = annotation['user'];
    final quadPoints = annotation['quadPoints'];
    final highlight = oldAnnotation is Dict ? oldAnnotation : Dict(xref);
    highlight.setIfNotExists('Type', Name.get('Annot'));
    highlight.setIfNotExists('Subtype', Name.get('Highlight'));
    highlight.set(
      oldAnnotation is Dict ? 'M' : 'CreationDate',
      'D:${_modificationDate(date)}',
    );
    highlight.setIfArray('Rect', rect);
    highlight.setIfNotExists('F', 4);
    highlight.setIfNotExists('Border', <num>[0, 0, 0]);
    highlight.setIfNumber('Rotate', rotation);
    highlight.setIfArray('QuadPoints', quadPoints);
    highlight.setIfArray('C', getPdfColorArray(color));
    highlight.setIfNumber('CA', opacity);
    highlight.setIfDefined('T', stringToAsciiOrUTF16BE(user as String?));

    if (apRef != null || ap != null) {
      final n = Dict(xref);
      highlight.set('AP', n);
      n.set('N', apRef ?? ap);
    }

    return highlight;
  }

  static Future<BaseStream?> createNewAppearanceStream(
    Map<String, dynamic> annotation,
    dynamic xref,
    NewAnnotationParams params,
  ) async {
    final color = _editorColor(annotation['color']);
    final rect = annotation['rect'];
    final outlines = annotation['outlines'];
    final opacity = annotation['opacity'];
    if (color == null) {
      return null;
    }

    final appearanceBuffer = <String>[
      getPdfColor(color, /* isFill */ true),
      '/R0 gs',
    ];

    final buffer = <String>[];
    for (final item in outlines as List) {
      final outline = _editorNumbers(item);
      buffer
        ..clear()
        ..add('${numberToString(outline[0])} ${numberToString(outline[1])} m');
      for (var i = 2, ii = outline.length; i < ii; i += 2) {
        buffer.add(
          '${numberToString(outline[i])} ${numberToString(outline[i + 1])} l',
        );
      }
      buffer.add('h');
      appearanceBuffer.add(buffer.join('\n'));
    }
    appearanceBuffer.add('f*');
    final appearance = appearanceBuffer.join('\n');

    final appearanceStreamDict = Dict(xref);
    appearanceStreamDict.set('FormType', 1);
    appearanceStreamDict.setIfName('Subtype', 'Form');
    appearanceStreamDict.setIfName('Type', 'XObject');
    appearanceStreamDict.set('BBox', rect);
    appearanceStreamDict.set('Length', appearance.length);

    final resources = Dict(xref);
    final extGState = Dict(xref);
    resources.set('ExtGState', extGState);
    appearanceStreamDict.set('Resources', resources);
    final r0 = Dict(xref);
    extGState.set('R0', r0);
    r0.setIfName('BM', 'Multiply');

    if (opacity != 1) {
      r0.set('ca', opacity);
      r0.setIfName('Type', 'ExtGState');
    }

    final ap = StringStream(appearance);
    ap.dict = appearanceStreamDict;

    return ap;
  }
}

class UnderlineAnnotation extends MarkupAnnotation {
  UnderlineAnnotation(AnnotationParams params) : super(params) {
    final dict = params.dict;
    final xref = params.xref;

    final quadPoints = getQuadPoints(dict, null);
    data['quadPoints'] = quadPoints;
    if (quadPoints != null) {
      if (appearance == null) {
        // Default color is black
        final strokeColor = getPdfColorArray(color, const <double>[0, 0, 0]);
        final strokeAlpha = dict.get('CA');

        // The values 0.571 and 1.3 below corresponds to what Acrobat is doing.
        _setDefaultAppearance(
          xref: xref,
          extra: '[] 0 d 0.571 w',
          strokeColor: strokeColor,
          strokeAlpha: strokeAlpha,
          pointsCallback: (buffer, points) {
            buffer.addAll(<String>[
              '${_js(points[4])} ${_js(points[5] + 1.3)} m',
              '${_js(points[6])} ${_js(points[7] + 1.3)} l',
              'S',
            ]);
            return <num>[points[0], points[7], points[2], points[3]];
          },
        );
      }
    } else {
      data['popupRef'] = null;
    }
  }

  @override
  bool get overlaysTextContent => true;
}

class SquigglyAnnotation extends MarkupAnnotation {
  SquigglyAnnotation(AnnotationParams params) : super(params) {
    final dict = params.dict;
    final xref = params.xref;

    final quadPoints = getQuadPoints(dict, null);
    data['quadPoints'] = quadPoints;
    if (quadPoints != null) {
      if (appearance == null) {
        // Default color is black
        final strokeColor = getPdfColorArray(color, const <double>[0, 0, 0]);
        final strokeAlpha = dict.get('CA');

        _setDefaultAppearance(
          xref: xref,
          extra: '[] 0 d 1 w',
          strokeColor: strokeColor,
          strokeAlpha: strokeAlpha,
          pointsCallback: (buffer, points) {
            final dy = (points[1] - points[5]) / 6;
            var shift = dy;
            num x = points[4];
            final y = points[5];
            final xEnd = points[6];
            buffer.add('${_js(x)} ${_js(y + shift)} m');
            do {
              x += 2;
              shift = shift == 0 ? dy : 0;
              buffer.add('${_js(x)} ${_js(y + shift)} l');
            } while (x < xEnd);
            buffer.add('S');
            return <num>[points[4], y - 2 * dy, xEnd, y + 2 * dy];
          },
        );
      }
    } else {
      data['popupRef'] = null;
    }
  }

  @override
  bool get overlaysTextContent => true;
}

class StrikeOutAnnotation extends MarkupAnnotation {
  StrikeOutAnnotation(AnnotationParams params) : super(params) {
    final dict = params.dict;
    final xref = params.xref;

    final quadPoints = getQuadPoints(dict, null);
    data['quadPoints'] = quadPoints;
    if (quadPoints != null) {
      if (appearance == null) {
        // Default color is black
        final strokeColor = getPdfColorArray(color, const <double>[0, 0, 0]);
        final strokeAlpha = dict.get('CA');

        _setDefaultAppearance(
          xref: xref,
          extra: '[] 0 d 1 w',
          strokeColor: strokeColor,
          strokeAlpha: strokeAlpha,
          pointsCallback: (buffer, points) {
            buffer.addAll(<String>[
              '${_js((points[0] + points[4]) / 2)} '
                  '${_js((points[1] + points[5]) / 2)} m',
              '${_js((points[2] + points[6]) / 2)} '
                  '${_js((points[3] + points[7]) / 2)} l',
              'S',
            ]);
            return <num>[points[0], points[7], points[2], points[3]];
          },
        );
      }
    } else {
      data['popupRef'] = null;
    }
  }

  @override
  bool get overlaysTextContent => true;
}

class StampAnnotation extends MarkupAnnotation {
  StampAnnotation(AnnotationParams params) : super(params) {
    data['hasOwnCanvas'] = data['noRotate'];
    data['isEditable'] = data['noHTML'] != true;
    // We want to be able to add mouse listeners to the annotation.
    data['noHTML'] = false;
  }

  bool? _savedHasOwnCanvas;

  @override
  bool mustBeViewedWhenEditing(bool isEditing, [Set<String>? modifiedIds]) {
    if (isEditing) {
      if (data['isEditable'] != true) {
        return true;
      }
      // When we're editing, we want to ensure that the stamp annotation is
      // drawn on a canvas in order to use it in the annotation editor layer.
      _savedHasOwnCanvas ??= data['hasOwnCanvas'] == true;
      data['hasOwnCanvas'] = true;
      return true;
    }
    if (_savedHasOwnCanvas != null) {
      data['hasOwnCanvas'] = _savedHasOwnCanvas;
      _savedHasOwnCanvas = null;
    }

    return !(modifiedIds?.contains(data['id']) ?? false);
  }

  /// Creates the image (and its soft mask) of a stamp.
  ///
  /// Upstream draws the bitmap on an `OffscreenCanvas` and encodes it as a
  /// JPEG image; there's no image encoder in the (pure Dart) core, hence the
  /// image is stored uncompressed (DeviceRGB, 8 bits per component).
  static Future<StampImage> createImage(
      StampBitmap bitmap, dynamic xref) async {
    // TODO: when printing, we could have a specific internal colorspace
    // (e.g. something like DeviceRGBA) in order avoid any conversion (i.e. no
    // jpeg, no rgba to rgb conversion, etc...)

    final width = bitmap.width, height = bitmap.height;
    final data = bitmap.rgba;
    final pixels = width * height;
    var hasAlpha = false;
    for (var i = 0; i < pixels; i++) {
      if (data[i * 4 + 3] != 0xff) {
        hasAlpha = true;
        break;
      }
    }

    // As upstream, the image is drawn on a white background in order to
    // remove the transparency from the color data.
    final rgb = Uint8List(pixels * 3);
    for (var i = 0; i < pixels; i++) {
      final alpha = data[i * 4 + 3];
      for (var c = 0; c < 3; c++) {
        final value = data[i * 4 + c];
        rgb[i * 3 + c] = hasAlpha
            ? ((value * alpha + 0xff * (0xff - alpha)) / 0xff).round()
            : value;
      }
    }

    final xobjectName = Name.get('XObject');
    final imageName = Name.get('Image');
    final image = Dict(xref);
    image.set('Type', xobjectName);
    image.set('Subtype', imageName);
    image.set('BitsPerComponent', 8);
    image.setIfName('ColorSpace', 'DeviceRGB');
    image.setIfName('Filter', 'DCTDecode');
    image.set('BBox', <num>[0, 0, width, height]);
    image.set('Width', width);
    image.set('Height', height);

    Stream? smaskStream;
    if (hasAlpha) {
      final alphaBuffer = Uint8List(pixels);
      for (var i = 0; i < pixels; i++) {
        alphaBuffer[i] = data[i * 4 + 3];
      }

      final smask = Dict(xref);
      smask.set('Type', xobjectName);
      smask.set('Subtype', imageName);
      smask.set('BitsPerComponent', 8);
      smask.setIfName('ColorSpace', 'DeviceGray');
      smask.set('Width', width);
      smask.set('Height', height);

      smaskStream = Stream(alphaBuffer, 0, 0, smask);
    }
    // `convertToBlob({ type: "image/jpeg", quality: 1 })` upstream.
    final jpegBytes = encodeJpeg(rgb, width, height);
    final imageStream = Stream(jpegBytes, 0, jpegBytes.length, image);

    return StampImage(
      imageStream: imageStream,
      smaskStream: smaskStream,
      width: width,
      height: height,
    );
  }

  static const _NewAnnotationType _newType = _NewAnnotationType(
    createNewDict: createNewDict,
    createNewAppearanceStream: createNewAppearanceStream,
    create: StampAnnotation.new,
  );

  static Future<List<Map<String, dynamic>>> createNewAnnotation(
    dynamic xref,
    Map<String, dynamic> annotation,
    RefSetCache changes,
    NewAnnotationParams params,
  ) =>
      MarkupAnnotation._createNewAnnotation(
        _newType,
        xref,
        annotation,
        changes,
        params,
      );

  static Future<MarkupAnnotation> createNewPrintAnnotation(
    AnnotationGlobals annotationGlobals,
    dynamic xref,
    Map<String, dynamic> annotation,
    NewAnnotationParams params,
  ) =>
      MarkupAnnotation._createNewPrintAnnotation(
        _newType,
        annotationGlobals,
        xref,
        annotation,
        params,
      );

  static Dict createNewDict(
    Map<String, dynamic> annotation,
    dynamic xref, {
    Ref? apRef,
    BaseStream? ap,
  }) {
    final date = annotation['date'];
    final oldAnnotation = annotation['oldAnnotation'];
    final rect = annotation['rect'];
    final rotation = annotation['rotation'];
    final user = annotation['user'];
    final stamp = oldAnnotation is Dict ? oldAnnotation : Dict(xref);
    stamp.setIfNotExists('Type', Name.get('Annot'));
    stamp.setIfNotExists('Subtype', Name.get('Stamp'));
    stamp.set(
      oldAnnotation is Dict ? 'M' : 'CreationDate',
      'D:${_modificationDate(date)}',
    );
    stamp.setIfArray('Rect', rect);
    stamp.setIfNotExists('F', 4);
    stamp.setIfNotExists('Border', <num>[0, 0, 0]);
    stamp.setIfNumber('Rotate', rotation);
    stamp.setIfDefined('T', stringToAsciiOrUTF16BE(user as String?));

    if (apRef != null || ap != null) {
      final n = Dict(xref);
      stamp.set('AP', n);
      n.set('N', apRef ?? ap);
    }

    return stamp;
  }

  static Future<BaseStream?> _createNewAppearanceStreamForDrawing(
    Map<String, dynamic> annotation,
    dynamic xref,
  ) async {
    final areContours = annotation['areContours'] == true;
    final color = _editorColor(annotation['color']);
    final rect = annotation['rect'];
    final lines = annotation['lines'] as List;
    final thickness = annotation['thickness'];
    if (color == null) {
      return null;
    }

    final appearanceBuffer = <String>[
      '${_js(thickness)} w 1 J 1 j',
      getPdfColor(color, /* isFill */ areContours),
    ];

    for (final item in lines) {
      final line = _editorNumbers(item);
      _appendDrawingPath(appearanceBuffer, line);
      if (line.length == 6) {
        appearanceBuffer.add(
          '${numberToString(line[4])} ${numberToString(line[5])} l',
        );
      }
    }
    appearanceBuffer.add(areContours ? 'F' : 'S');

    final appearance = appearanceBuffer.join('\n');

    final appearanceStreamDict = Dict(xref);
    appearanceStreamDict.set('FormType', 1);
    appearanceStreamDict.setIfName('Subtype', 'Form');
    appearanceStreamDict.setIfName('Type', 'XObject');
    appearanceStreamDict.set('BBox', rect);
    appearanceStreamDict.set('Length', appearance.length);

    final ap = StringStream(appearance);
    ap.dict = appearanceStreamDict;

    return ap;
  }

  static Future<BaseStream?> createNewAppearanceStream(
    Map<String, dynamic> annotation,
    dynamic xref,
    NewAnnotationParams params,
  ) async {
    if (annotation['oldAnnotation'] != null) {
      // We'll use the AP we already have.
      return null;
    }
    if (annotation['isSignature'] == true) {
      return _createNewAppearanceStreamForDrawing(annotation, xref);
    }

    final rotation = _toInteger(annotation['rotation']) ?? 0;
    final image = params.image!;
    final imageRef = image.imageRef;
    final width = image.width, height = image.height;
    final resources = Dict(xref);
    final xobject = Dict(xref);
    resources.set('XObject', xobject);
    xobject.set('Im0', imageRef);
    final appearance = 'q $width 0 0 $height 0 0 cm /Im0 Do Q';

    final appearanceStreamDict = Dict(xref);
    appearanceStreamDict.set('FormType', 1);
    appearanceStreamDict.setIfName('Subtype', 'Form');
    appearanceStreamDict.setIfName('Type', 'XObject');
    appearanceStreamDict.set('BBox', <num>[0, 0, width, height]);
    appearanceStreamDict.set('Resources', resources);

    if (rotation != 0) {
      final matrix = getRotationMatrix(rotation, width, height);
      appearanceStreamDict.set('Matrix', matrix);
    }

    final ap = StringStream(appearance);
    ap.dict = appearanceStreamDict;

    return ap;
  }
}

class FileAttachmentAnnotation extends MarkupAnnotation {
  FileAttachmentAnnotation(AnnotationParams params) : super(params) {
    final dict = params.dict;
    final file = FileSpec(dict.get('FS'));

    data['hasOwnCanvas'] = data['noRotate'];
    data['noHTML'] = false;
    data['file'] = file.serializable;

    final name = dict.get('Name');
    data['name'] = name is Name ? stringToPDFString(name.name) : 'PushPin';

    final fillAlpha = dict.get('ca');
    data['fillAlpha'] =
        fillAlpha is num && fillAlpha >= 0 && fillAlpha <= 1 ? fillAlpha : null;
  }
}
