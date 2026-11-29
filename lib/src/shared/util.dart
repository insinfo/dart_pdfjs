// Copyright 2012 Mozilla Foundation (original JS)
// Ported to Dart, 2026. Apache License 2.0.

import 'dart:convert';
import 'dart:typed_data';
import 'dart:math' as math;

// --- Constants ---

const List<double> bboxInit = [
  double.infinity,
  double.infinity,
  double.negativeInfinity,
  double.negativeInfinity
];

final Float32List f32BboxInit = Float32List.fromList([
  double.infinity,
  double.infinity,
  double.negativeInfinity,
  double.negativeInfinity,
]);

const List<double> fontIdentityMatrix = [0.001, 0, 0, 0.001, 0, 0];

const double lineFactor = 1.35;
const double lineDescentFactor = 0.35;
const double baselineFactor = lineDescentFactor / lineFactor;

// --- Enums / Flag classes ---

abstract class RenderingIntentFlag {
  static const int any = 0x01;
  static const int display = 0x02;
  static const int print = 0x04;
  static const int save = 0x08;
  static const int annotationsForms = 0x10;
  static const int annotationsStorage = 0x20;
  static const int annotationsDisable = 0x40;
  static const int isEditing = 0x80;
  static const int opList = 0x100;

  static const int DISPLAY = display;
  static const int PRINT = print;
  static const int ANY = any;
  static const int SAVE = save;
}

abstract class AnnotationMode {
  static const int disable = 0;
  static const int enable = 1;
  static const int enableForms = 2;
  static const int enableStorage = 3;
}

const String annotationEditorPrefix = 'pdfjs_internal_editor_';

abstract class AnnotationEditorType {
  static const int disable = -1;
  static const int none = 0;
  static const int freetext = 3;
  static const int highlight = 9;
  static const int stamp = 13;
  static const int ink = 15;
  static const int popup = 16;
  static const int signature = 101;
  static const int comment = 102;
}

abstract class AnnotationEditorParamsType {
  static const int resize = 1;
  static const int create = 2;
  static const int freetextSize = 11;
  static const int freetextColor = 12;
  static const int freetextOpacity = 13;
  static const int inkColor = 21;
  static const int inkThickness = 22;
  static const int inkOpacity = 23;
  static const int highlightColor = 31;
  static const int highlightThickness = 32;
  static const int highlightFree = 33;
  static const int highlightShowAll = 34;
  static const int drawStep = 41;
}

abstract class PermissionFlag {
  static const int print = 0x04;
  static const int modifyContents = 0x08;
  static const int copy = 0x10;
  static const int modifyAnnotations = 0x20;
  static const int fillInteractiveForms = 0x100;
  static const int copyForAccessibility = 0x200;
  static const int assemble = 0x400;
  static const int printHighQuality = 0x800;
}

abstract class MeshFigureType {
  static const int triangles = 1;
  static const int lattice = 2;
  static const int patch = 3;
}

abstract class TextRenderingMode {
  static const int fill = 0;
  static const int stroke = 1;
  static const int fillStroke = 2;
  static const int invisible = 3;
  static const int fillAddToPath = 4;
  static const int strokeAddToPath = 5;
  static const int fillStrokeAddToPath = 6;
  static const int addToPath = 7;
  static const int fillStrokeMask = 3;
  static const int addToPathFlag = 4;
}

abstract class ImageKind {
  static const int grayscale1bpp = 1;
  static const int rgb24bpp = 2;
  static const int rgba32bpp = 3;

  static const int GRAYSCALE_1BPP = grayscale1bpp;
  static const int RGB_24BPP = rgb24bpp;
  static const int RGBA_32BPP = rgba32bpp;
}

abstract class AnnotationType {
  static const int text = 1;
  static const int link = 2;
  static const int freetext = 3;
  static const int line = 4;
  static const int square = 5;
  static const int circle = 6;
  static const int polygon = 7;
  static const int polyline = 8;
  static const int highlight = 9;
  static const int underline = 10;
  static const int squiggly = 11;
  static const int strikeout = 12;
  static const int stamp = 13;
  static const int caret = 14;
  static const int ink = 15;
  static const int popup = 16;
  static const int fileattachment = 17;
  static const int sound = 18;
  static const int movie = 19;
  static const int widget = 20;
  static const int screen = 21;
  static const int printermark = 22;
  static const int trapnet = 23;
  static const int watermark = 24;
  static const int threed = 25;
  static const int redact = 26;
}

abstract class AnnotationReplyType {
  static const String group = 'Group';
  static const String reply = 'R';
}

abstract class AnnotationFlag {
  static const int invisible = 0x01;
  static const int hidden = 0x02;
  static const int print = 0x04;
  static const int noZoom = 0x08;
  static const int noRotate = 0x10;
  static const int noView = 0x20;
  static const int readOnly = 0x40;
  static const int locked = 0x80;
  static const int toggleNoView = 0x100;
  static const int lockedContents = 0x200;
}

abstract class AnnotationFieldFlag {
  static const int readOnly = 0x0000001;
  static const int required = 0x0000002;
  static const int noExport = 0x0000004;
  static const int multiline = 0x0001000;
  static const int password = 0x0002000;
  static const int noToggleToOff = 0x0004000;
  static const int radio = 0x0008000;
  static const int pushButton = 0x0010000;
  static const int combo = 0x0020000;
  static const int edit = 0x0040000;
  static const int sort = 0x0080000;
  static const int fileSelect = 0x0100000;
  static const int multiSelect = 0x0200000;
  static const int doNotSpellCheck = 0x0400000;
  static const int doNotScroll = 0x0800000;
  static const int comb = 0x1000000;
  static const int richText = 0x2000000;
  static const int radiosInUnison = 0x2000000;
  static const int commitOnSelChange = 0x4000000;
}

abstract class AnnotationBorderStyleType {
  static const int solid = 1;
  static const int dashed = 2;
  static const int beveled = 3;
  static const int inset = 4;
  static const int underline = 5;
}

const Map<String, String> annotationActionEventType = {
  'E': 'Mouse Enter',
  'X': 'Mouse Exit',
  'D': 'Mouse Down',
  'U': 'Mouse Up',
  'Fo': 'Focus',
  'Bl': 'Blur',
  'PO': 'PageOpen',
  'PC': 'PageClose',
  'PV': 'PageVisible',
  'PI': 'PageInvisible',
  'K': 'Keystroke',
  'F': 'Format',
  'V': 'Validate',
  'C': 'Calculate',
};

const Map<String, String> documentActionEventType = {
  'WC': 'WillClose',
  'WS': 'WillSave',
  'DS': 'DidSave',
  'WP': 'WillPrint',
  'DP': 'DidPrint',
};

const Map<String, String> pageActionEventType = {
  'O': 'PageOpen',
  'C': 'PageClose',
};

abstract class VerbosityLevel {
  static const int errors = 0;
  static const int warnings = 1;
  static const int infos = 5;
}

// All the possible operations for an operator list.
abstract class OPS {
  static const int dependency = 1;
  static const int setLineWidth = 2;
  static const int setLineCap = 3;
  static const int setLineJoin = 4;
  static const int setMiterLimit = 5;
  static const int setDash = 6;
  static const int setRenderingIntent = 7;
  static const int setFlatness = 8;
  static const int setGState = 9;
  static const int save = 10;
  static const int restore = 11;
  static const int transform = 12;
  static const int moveTo = 13;
  static const int lineTo = 14;
  static const int curveTo = 15;
  static const int curveTo2 = 16;
  static const int curveTo3 = 17;
  static const int closePath = 18;
  static const int rectangle = 19;
  static const int stroke = 20;
  static const int closeStroke = 21;
  static const int fill = 22;
  static const int eoFill = 23;
  static const int fillStroke = 24;
  static const int eoFillStroke = 25;
  static const int closeFillStroke = 26;
  static const int closeEOFillStroke = 27;
  static const int endPath = 28;
  static const int clip = 29;
  static const int eoClip = 30;
  static const int beginText = 31;
  static const int endText = 32;
  static const int setCharSpacing = 33;
  static const int setWordSpacing = 34;
  static const int setHScale = 35;
  static const int setLeading = 36;
  static const int setFont = 37;
  static const int setTextRenderingMode = 38;
  static const int setTextRise = 39;
  static const int moveText = 40;
  static const int setLeadingMoveText = 41;
  static const int setTextMatrix = 42;
  static const int nextLine = 43;
  static const int showText = 44;
  static const int showSpacedText = 45;
  static const int nextLineShowText = 46;
  static const int nextLineSetSpacingShowText = 47;
  static const int setCharWidth = 48;
  static const int setCharWidthAndBounds = 49;
  static const int setStrokeColorSpace = 50;
  static const int setFillColorSpace = 51;
  static const int setStrokeColor = 52;
  static const int setStrokeColorN = 53;
  static const int setFillColor = 54;
  static const int setFillColorN = 55;
  static const int setStrokeGray = 56;
  static const int setFillGray = 57;
  static const int setStrokeRGBColor = 58;
  static const int setFillRGBColor = 59;
  static const int setStrokeCMYKColor = 60;
  static const int setFillCMYKColor = 61;
  static const int shadingFill = 62;
  static const int beginInlineImage = 63;
  static const int beginImageData = 64;
  static const int endInlineImage = 65;
  static const int paintXObject = 66;
  static const int markPoint = 67;
  static const int markPointProps = 68;
  static const int beginMarkedContent = 69;
  static const int beginMarkedContentProps = 70;
  static const int endMarkedContent = 71;
  static const int beginCompat = 72;
  static const int endCompat = 73;
  static const int paintFormXObjectBegin = 74;
  static const int paintFormXObjectEnd = 75;
  static const int beginGroup = 76;
  static const int endGroup = 77;
  static const int beginAnnotation = 80;
  static const int endAnnotation = 81;
  static const int paintImageMaskXObject = 83;
  static const int paintImageMaskXObjectGroup = 84;
  static const int paintImageXObject = 85;
  static const int paintInlineImageXObject = 86;
  static const int paintInlineImageXObjectGroup = 87;
  static const int paintImageXObjectRepeat = 88;
  static const int paintImageMaskXObjectRepeat = 89;
  static const int paintSolidColorImageMask = 90;
  static const int constructPath = 91;
  static const int setStrokeTransparent = 92;
  static const int setFillTransparent = 93;
  static const int rawFillPath = 94;
}

abstract class DrawOPS {
  static const int moveTo = 0;
  static const int lineTo = 1;
  static const int curveTo = 2;
  static const int quadraticCurveTo = 3;
  static const int closePath = 4;
}

abstract class PasswordResponses {
  static const int needPassword = 1;
  static const int incorrectPassword = 2;
}

// --- Verbosity ---

int _verbosity = VerbosityLevel.warnings;

void setVerbosityLevel(int level) {
  _verbosity = level;
}

int getVerbosityLevel() => _verbosity;

void info(String msg) {
  if (_verbosity >= VerbosityLevel.infos) {
    print('Info: $msg');
  }
}

void warn(String msg) {
  if (_verbosity >= VerbosityLevel.warnings) {
    print('Warning: $msg');
  }
}

Never unreachable(String msg) {
  throw StateError(msg);
}

void assert_(bool cond, String msg) {
  if (!cond) {
    unreachable(msg);
  }
}

// --- Exceptions ---

class BaseException implements Exception {
  final String message;
  final String name;
  BaseException(this.message, this.name);
  @override
  String toString() => '$name: $message';
}

class PasswordException extends BaseException {
  final int code;
  PasswordException(String msg, this.code) : super(msg, 'PasswordException');
}

class UnknownErrorException extends BaseException {
  final String details;
  UnknownErrorException(String msg, this.details)
      : super(msg, 'UnknownErrorException');
}

class InvalidPDFException extends BaseException {
  InvalidPDFException(String msg) : super(msg, 'InvalidPDFException');
}

class ResponseException extends BaseException {
  final int status;
  final bool missing;
  ResponseException(String msg, this.status, this.missing)
      : super(msg, 'ResponseException');
}

class FormatError extends BaseException {
  FormatError(String msg) : super(msg, 'FormatError');
}

class AbortException extends BaseException {
  AbortException(String msg) : super(msg, 'AbortException');
}

// --- Utility functions ---

String bytesToString(List<int> bytes) {
  final sb = StringBuffer();
  for (final b in bytes) {
    sb.writeCharCode(b);
  }
  return sb.toString();
}

Uint8List stringToBytes(String str) {
  final length = str.length;
  final bytes = Uint8List(length);
  for (int i = 0; i < length; i++) {
    bytes[i] = str.codeUnitAt(i) & 0xff;
  }
  return bytes;
}

String stringToUTF8String(String str) {
  return utf8.decode(str.codeUnits);
}

T shadow<T>(Object obj, String prop, T value, [bool nonSerializable = false]) {
  return value;
}

bool _isValidProtocol(Uri uri) {
  switch (uri.scheme.toLowerCase()) {
    case 'http':
    case 'https':
    case 'ftp':
    case 'mailto':
    case 'tel':
      return true;
  }
  return false;
}

Uri? createValidAbsoluteUrl(
  String? url, [
  String? baseUrl,
  bool addDefaultProtocol = false,
  bool tryConvertEncoding = false,
]) {
  if (url == null || url.isEmpty) {
    return null;
  }
  var currentUrl = url;
  if (addDefaultProtocol && currentUrl.startsWith('www.')) {
    final dotCount = '.'.allMatches(currentUrl).length;
    if (dotCount >= 2) {
      currentUrl = 'http://$currentUrl';
    }
  }
  if (tryConvertEncoding) {
    try {
      currentUrl = stringToUTF8String(currentUrl);
    } catch (_) {}
  }

  final Uri? absoluteUrl;
  try {
    if (baseUrl != null && baseUrl.isNotEmpty) {
      absoluteUrl = Uri.parse(baseUrl).resolve(currentUrl);
    } else {
      absoluteUrl = Uri.parse(currentUrl);
    }
  } catch (_) {
    return null;
  }
  if (!absoluteUrl.hasScheme || !_isValidProtocol(absoluteUrl)) {
    return null;
  }
  return _normalizeLikeUrlHref(absoluteUrl);
}

const Set<String> _specialSchemes = {'http', 'https', 'ws', 'wss', 'ftp', 'file'};

/// Applies the parts of the WHATWG URL serialization (`URL.href`) that Dart's
/// [Uri] doesn't: special-scheme URLs get a `/` path when it is empty, and
/// their dot segments are removed. (Host lowercasing and default-port removal
/// are already done by [Uri].)
Uri _normalizeLikeUrlHref(Uri uri) {
  if (!_specialSchemes.contains(uri.scheme)) {
    return uri;
  }
  var result = uri;
  if (result.hasAuthority && result.path.isEmpty) {
    result = result.replace(path: '/');
  }
  return result.normalizePath();
}

int objectSize(Map<String, dynamic> obj) => obj.length;

bool isLittleEndian() {
  final buffer8 = Uint8List(4);
  buffer8[0] = 1;
  final view32 = buffer8.buffer.asUint32List(0, 1);
  return view32[0] == 1;
}

// --- Hex numbers table ---

final List<String> hexNumbers = List<String>.generate(
  256,
  (n) => n.toRadixString(16).padLeft(2, '0'),
);

// --- Util class ---

class PdfJsUtil {
  PdfJsUtil._();

  static String makeHexColor(int r, int g, int b) {
    return '#${hexNumbers[r]}${hexNumbers[g]}${hexNumbers[b]}';
  }

  static void scaleMinMax(List<double> transform, List<double> minMax) {
    double temp;
    if (transform[0] != 0) {
      if (transform[0] < 0) {
        temp = minMax[0];
        minMax[0] = minMax[2];
        minMax[2] = temp;
      }
      minMax[0] *= transform[0];
      minMax[2] *= transform[0];
      if (transform[3] < 0) {
        temp = minMax[1];
        minMax[1] = minMax[3];
        minMax[3] = temp;
      }
      minMax[1] *= transform[3];
      minMax[3] *= transform[3];
    } else {
      temp = minMax[0];
      minMax[0] = minMax[1];
      minMax[1] = temp;
      temp = minMax[2];
      minMax[2] = minMax[3];
      minMax[3] = temp;
      if (transform[1] < 0) {
        temp = minMax[1];
        minMax[1] = minMax[3];
        minMax[3] = temp;
      }
      minMax[1] *= transform[1];
      minMax[3] *= transform[1];
      if (transform[2] < 0) {
        temp = minMax[0];
        minMax[0] = minMax[2];
        minMax[2] = temp;
      }
      minMax[0] *= transform[2];
      minMax[2] *= transform[2];
    }
    minMax[0] += transform[4];
    minMax[1] += transform[5];
    minMax[2] += transform[4];
    minMax[3] += transform[5];
  }

  /// Concatenates two transformation matrices.
  static List<double> transform(List<double> m1, List<double> m2) {
    // Each element is read once (the lists may be of different kinds, whose
    // accesses are polymorphic in JavaScript).
    final a0 = m1[0], a1 = m1[1], a2 = m1[2], a3 = m1[3], a4 = m1[4];
    final a5 = m1[5];
    final b0 = m2[0], b1 = m2[1], b2 = m2[2], b3 = m2[3], b4 = m2[4];
    final b5 = m2[5];
    return [
      a0 * b0 + a2 * b1,
      a1 * b0 + a3 * b1,
      a0 * b2 + a2 * b3,
      a1 * b2 + a3 * b3,
      a0 * b4 + a2 * b5 + a4,
      a1 * b4 + a3 * b5 + a5,
    ];
  }

  /// For 2d affine transforms.
  static void applyTransform(List<double> p, List<double> m, [int pos = 0]) {
    final p0 = p[pos];
    final p1 = p[pos + 1];
    p[pos] = p0 * m[0] + p1 * m[2] + m[4];
    p[pos + 1] = p0 * m[1] + p1 * m[3] + m[5];
  }

  static void applyInverseTransform(List<double> p, List<double> m) {
    final p0 = p[0];
    final p1 = p[1];
    final d = m[0] * m[3] - m[1] * m[2];
    p[0] = (p0 * m[3] - p1 * m[2] + m[2] * m[5] - m[4] * m[3]) / d;
    p[1] = (-p0 * m[1] + p1 * m[0] + m[4] * m[1] - m[5] * m[0]) / d;
  }

  static List<double> inverseTransform(List<double> m) {
    final d = m[0] * m[3] - m[1] * m[2];
    return [
      m[3] / d,
      -m[1] / d,
      -m[2] / d,
      m[0] / d,
      (m[2] * m[5] - m[4] * m[3]) / d,
      (m[4] * m[1] - m[5] * m[0]) / d,
    ];
  }

  static void singularValueDecompose2dScale(
      List<double> matrix, List<double> output) {
    final m0 = matrix[0], m1 = matrix[1], m2 = matrix[2], m3 = matrix[3];
    final a = m0 * m0 + m1 * m1;
    final b = m0 * m2 + m1 * m3;
    final c = m2 * m2 + m3 * m3;
    final first = (a + c) / 2;
    final second = math.sqrt(first * first - (a * c - b * b));
    output[0] = math.sqrt(first + second == 0 ? 1 : first + second);
    output[1] = math.sqrt(first - second == 0 ? 1 : first - second);
  }

  static List<double> normalizeRect(List<double> rect) {
    final r = List<double>.from(rect);
    if (rect[0] > rect[2]) {
      r[0] = rect[2];
      r[2] = rect[0];
    }
    if (rect[1] > rect[3]) {
      r[1] = rect[3];
      r[3] = rect[1];
    }
    return r;
  }

  static List<double>? intersect(List<double> rect1, List<double> rect2) {
    final xLow =
        math.max(math.min(rect1[0], rect1[2]), math.min(rect2[0], rect2[2]));
    final xHigh =
        math.min(math.max(rect1[0], rect1[2]), math.max(rect2[0], rect2[2]));
    if (xLow > xHigh) return null;
    final yLow =
        math.max(math.min(rect1[1], rect1[3]), math.min(rect2[1], rect2[3]));
    final yHigh =
        math.min(math.max(rect1[1], rect1[3]), math.max(rect2[1], rect2[3]));
    if (yLow > yHigh) return null;
    return [xLow, yLow, xHigh, yHigh];
  }

  static void bezierBoundingBox(double x0, double y0, double x1, double y1,
      double x2, double y2, double x3, double y3, List<double> minMax) {
    minMax[0] = math.min(minMax[0], math.min(x0, x3));
    minMax[1] = math.min(minMax[1], math.min(y0, y3));
    minMax[2] = math.max(minMax[2], math.max(x0, x3));
    minMax[3] = math.max(minMax[3], math.max(y0, y3));

    _getExtremum(x0, x1, x2, x3, y0, y1, y2, y3, 3 * (-x0 + 3 * (x1 - x2) + x3),
        6 * (x0 - 2 * x1 + x2), 3 * (x1 - x0), minMax);
    _getExtremum(x0, x1, x2, x3, y0, y1, y2, y3, 3 * (-y0 + 3 * (y1 - y2) + y3),
        6 * (y0 - 2 * y1 + y2), 3 * (y1 - y0), minMax);
  }

  static void _getExtremumOnCurve(
      double x0,
      double x1,
      double x2,
      double x3,
      double y0,
      double y1,
      double y2,
      double y3,
      double t,
      List<double> minMax) {
    if (t <= 0 || t >= 1) return;
    final mt = 1 - t;
    final tt = t * t;
    final ttt = tt * t;
    final x = mt * (mt * (mt * x0 + 3 * t * x1) + 3 * tt * x2) + ttt * x3;
    final y = mt * (mt * (mt * y0 + 3 * t * y1) + 3 * tt * y2) + ttt * y3;
    minMax[0] = math.min(minMax[0], x);
    minMax[1] = math.min(minMax[1], y);
    minMax[2] = math.max(minMax[2], x);
    minMax[3] = math.max(minMax[3], y);
  }

  static void _getExtremum(
      double x0,
      double x1,
      double x2,
      double x3,
      double y0,
      double y1,
      double y2,
      double y3,
      double a,
      double b,
      double c,
      List<double> minMax) {
    if (a.abs() < 1e-12) {
      if (b.abs() >= 1e-12) {
        _getExtremumOnCurve(x0, x1, x2, x3, y0, y1, y2, y3, -c / b, minMax);
      }
      return;
    }
    final delta = b * b - 4 * c * a;
    if (delta < 0) return;
    final sqrtDelta = math.sqrt(delta);
    final a2 = 2 * a;
    _getExtremumOnCurve(
        x0, x1, x2, x3, y0, y1, y2, y3, (-b + sqrtDelta) / a2, minMax);
    _getExtremumOnCurve(
        x0, x1, x2, x3, y0, y1, y2, y3, (-b - sqrtDelta) / a2, minMax);
  }
}

// --- String utility functions ---

bool isArrayEqual(List arr1, List arr2) {
  if (arr1.length != arr2.length) return false;
  for (int i = 0; i < arr1.length; i++) {
    if (arr1[i] != arr2[i]) return false;
  }
  return true;
}

String getModificationDate([DateTime? date]) {
  date ??= DateTime.now();
  final utc = date.toUtc();
  return '${utc.year}'
      '${utc.month.toString().padLeft(2, '0')}'
      '${utc.day.toString().padLeft(2, '0')}'
      '${utc.hour.toString().padLeft(2, '0')}'
      '${utc.minute.toString().padLeft(2, '0')}'
      '${utc.second.toString().padLeft(2, '0')}';
}

String stripPath(String str) {
  final idx = str.lastIndexOf('/');
  return idx >= 0 ? str.substring(idx + 1) : str;
}

const Map<int, int> _pdfStringTranslateTable = {
  0x18: 0x02d8,
  0x19: 0x02c7,
  0x1a: 0x02c6,
  0x1b: 0x02d9,
  0x1c: 0x02dd,
  0x1d: 0x02db,
  0x1e: 0x02da,
  0x1f: 0x02dc,
  0x80: 0x2022,
  0x81: 0x2020,
  0x82: 0x2021,
  0x83: 0x2026,
  0x84: 0x2014,
  0x85: 0x2013,
  0x86: 0x0192,
  0x87: 0x2044,
  0x88: 0x2039,
  0x89: 0x203a,
  0x8a: 0x2212,
  0x8b: 0x2030,
  0x8c: 0x201e,
  0x8d: 0x201c,
  0x8e: 0x201d,
  0x8f: 0x2018,
  0x90: 0x2019,
  0x91: 0x201a,
  0x92: 0x2122,
  0x93: 0xfb01,
  0x94: 0xfb02,
  0x95: 0x0141,
  0x96: 0x0152,
  0x97: 0x0160,
  0x98: 0x0178,
  0x99: 0x017d,
  0x9a: 0x0131,
  0x9b: 0x0142,
  0x9c: 0x0153,
  0x9d: 0x0161,
  0x9e: 0x017e,
  0xa0: 0x20ac,
};

String _stripLanguageCodes(String str) {
  return str.replaceAll(RegExp(r'\x1b[^\x1b]*(?:\x1b|$)'), '');
}

String stringToPDFString(String str, {bool keepEscapeSequence = false}) {
  if (str.isEmpty) {
    return str;
  }

  final first = str.codeUnitAt(0);
  if (first >= 0xef) {
    Encoding? encoding;
    var bytes = stringToBytes(str);
    if (bytes.length >= 2 && bytes[0] == 0xfe && bytes[1] == 0xff) {
      if (bytes.length.isOdd) {
        bytes = Uint8List.sublistView(bytes, 0, bytes.length - 1);
      }
      encoding = const _Utf16Encoding(bigEndian: true);
    } else if (bytes.length >= 2 && bytes[0] == 0xff && bytes[1] == 0xfe) {
      if (bytes.length.isOdd) {
        bytes = Uint8List.sublistView(bytes, 0, bytes.length - 1);
      }
      encoding = const _Utf16Encoding(bigEndian: false);
    } else if (bytes.length >= 3 &&
        bytes[0] == 0xef &&
        bytes[1] == 0xbb &&
        bytes[2] == 0xbf) {
      encoding = utf8;
    }

    if (encoding != null) {
      try {
        final decoded = encoding.decode(bytes);
        return keepEscapeSequence ? decoded : _stripLanguageCodes(decoded);
      } catch (ex) {
        warn('stringToPDFString: "$ex".');
      }
    }
  }

  final buffer = StringBuffer();
  for (var i = 0; i < str.length; i++) {
    final charCode = str.codeUnitAt(i);
    if (!keepEscapeSequence && charCode == 0x1b) {
      while (++i < str.length && str.codeUnitAt(i) != 0x1b) {}
      continue;
    }
    buffer.writeCharCode(_pdfStringTranslateTable[charCode] ?? charCode);
  }
  return buffer.toString();
}

class _Utf16Encoding extends Encoding {
  const _Utf16Encoding({required this.bigEndian});

  final bool bigEndian;

  @override
  Converter<List<int>, String> get decoder => _Utf16Decoder(bigEndian);

  @override
  Converter<String, List<int>> get encoder =>
      throw UnsupportedError('UTF-16 encoding is not implemented.');

  @override
  String get name => bigEndian ? 'utf-16be' : 'utf-16le';
}

class _Utf16Decoder extends Converter<List<int>, String> {
  const _Utf16Decoder(this.bigEndian);

  final bool bigEndian;

  @override
  String convert(List<int> input) {
    final start = input.length >= 2 &&
            ((input[0] == 0xfe && input[1] == 0xff) ||
                (input[0] == 0xff && input[1] == 0xfe))
        ? 2
        : 0;
    final codes = <int>[];
    for (var i = start; i + 1 < input.length; i += 2) {
      codes.add(bigEndian
          ? (input[i] << 8) | input[i + 1]
          : input[i] | (input[i + 1] << 8));
    }
    return String.fromCharCodes(codes);
  }
}

bool isValidExplicitDest(
  dynamic dest,
  bool Function(dynamic) validRef,
  bool Function(dynamic) validName,
) {
  if (dest is! List || dest.length < 2) {
    return false;
  }
  final page = dest[0];
  final zoom = dest[1];
  if (!validRef(page) && page is! int) {
    return false;
  }
  if (!validName(zoom)) {
    return false;
  }

  final args = dest.sublist(2);
  var allowNull = true;
  final zoomName = zoom is Map ? zoom['name'] : (zoom as dynamic).name;
  switch (zoomName) {
    case 'XYZ':
      if (args.length < 2 || args.length > 3) {
        return false;
      }
      break;
    case 'Fit':
    case 'FitB':
      return args.isEmpty;
    case 'FitH':
    case 'FitBH':
    case 'FitV':
    case 'FitBV':
      if (args.length > 1) {
        return false;
      }
      break;
    case 'FitR':
      if (args.length != 4) {
        return false;
      }
      allowNull = false;
      break;
    default:
      return false;
  }
  for (final arg in args) {
    if (arg is num || (allowNull && arg == null)) {
      continue;
    }
    return false;
  }
  return true;
}

const String annotationPrefix = 'pdfjs_internal_id_';

class Util {
  static String makeHexColor(int r, int g, int b) {
    return '#${r.toRadixString(16).padLeft(2, '0')}${g.toRadixString(16).padLeft(2, '0')}${b.toRadixString(16).padLeft(2, '0')}';
  }

  static void scaleMinMax(List<num> transform, List<num> minMax) {
    num temp;
    if (transform[0] != 0) {
      if (transform[0] < 0) {
        temp = minMax[0];
        minMax[0] = minMax[2];
        minMax[2] = temp;
      }
      minMax[0] *= transform[0];
      minMax[2] *= transform[0];

      if (transform[3] < 0) {
        temp = minMax[1];
        minMax[1] = minMax[3];
        minMax[3] = temp;
      }
      minMax[1] *= transform[3];
      minMax[3] *= transform[3];
    } else {
      temp = minMax[0];
      minMax[0] = minMax[1];
      minMax[1] = temp;
      temp = minMax[2];
      minMax[2] = minMax[3];
      minMax[3] = temp;

      if (transform[1] < 0) {
        temp = minMax[1];
        minMax[1] = minMax[3];
        minMax[3] = temp;
      }
      minMax[1] *= transform[1];
      minMax[3] *= transform[1];

      if (transform[2] < 0) {
        temp = minMax[0];
        minMax[0] = minMax[2];
        minMax[2] = temp;
      }
      minMax[0] *= transform[2];
      minMax[2] *= transform[2];
    }
    minMax[0] += transform[4];
    minMax[1] += transform[5];
    minMax[2] += transform[4];
    minMax[3] += transform[5];
  }

  static List<double> transform(List<num> m1, List<num> m2) {
    // Each element is read once (the lists may be of different kinds, whose
    // accesses are polymorphic in JavaScript).
    final a0 = m1[0], a1 = m1[1], a2 = m1[2], a3 = m1[3], a4 = m1[4];
    final a5 = m1[5];
    final b0 = m2[0], b1 = m2[1], b2 = m2[2], b3 = m2[3], b4 = m2[4];
    final b5 = m2[5];
    return [
      (a0 * b0 + a2 * b1).toDouble(),
      (a1 * b0 + a3 * b1).toDouble(),
      (a0 * b2 + a2 * b3).toDouble(),
      (a1 * b2 + a3 * b3).toDouble(),
      (a0 * b4 + a2 * b5 + a4).toDouble(),
      (a1 * b4 + a3 * b5 + a5).toDouble(),
    ];
  }

  static void applyTransform(List<num> p, List<num> m, [int pos = 0]) {
    final p0 = p[pos];
    final p1 = p[pos + 1];
    p[pos] = p0 * m[0] + p1 * m[2] + m[4];
    p[pos + 1] = p0 * m[1] + p1 * m[3] + m[5];
  }

  static void applyTransformToBezier(List<num> p, List<num> transform,
      [int pos = 0]) {
    final m0 = transform[0];
    final m1 = transform[1];
    final m2 = transform[2];
    final m3 = transform[3];
    final m4 = transform[4];
    final m5 = transform[5];
    for (var i = 0; i < 6; i += 2) {
      final pI = p[pos + i];
      final pI1 = p[pos + i + 1];
      p[pos + i] = pI * m0 + pI1 * m2 + m4;
      p[pos + i + 1] = pI * m1 + pI1 * m3 + m5;
    }
  }

  static void applyInverseTransform(List<num> p, List<num> m) {
    final p0 = p[0];
    final p1 = p[1];
    final d = m[0] * m[3] - m[1] * m[2];
    p[0] = (p0 * m[3] - p1 * m[2] + m[2] * m[5] - m[4] * m[3]) / d;
    p[1] = (-p0 * m[1] + p1 * m[0] + m[4] * m[1] - m[5] * m[0]) / d;
  }

  static void axialAlignedBoundingBox(
    List<num> rect,
    List<num> transform,
    List<num> output,
  ) {
    // JavaScript numbers are doubles: computing in doubles also lets integer
    // inputs be written into a `Float32List` output.
    final m0 = transform[0].toDouble();
    final m1 = transform[1].toDouble();
    final m2 = transform[2].toDouble();
    final m3 = transform[3].toDouble();
    final m4 = transform[4].toDouble();
    final m5 = transform[5].toDouble();
    final r0 = rect[0].toDouble();
    final r1 = rect[1].toDouble();
    final r2 = rect[2].toDouble();
    final r3 = rect[3].toDouble();

    var a0 = m0 * r0 + m4;
    var a2 = a0;
    var a1 = m0 * r2 + m4;
    var a3 = a1;
    var b0 = m3 * r1 + m5;
    var b2 = b0;
    var b1 = m3 * r3 + m5;
    var b3 = b1;

    if (m1 != 0 || m2 != 0) {
      final m1r0 = m1 * r0;
      final m1r2 = m1 * r2;
      final m2r1 = m2 * r1;
      final m2r3 = m2 * r3;
      a0 += m2r1;
      a3 += m2r1;
      a1 += m2r3;
      a2 += m2r3;
      b0 += m1r0;
      b3 += m1r0;
      b1 += m1r2;
      b2 += m1r2;
    }

    output[0] = math.min(output[0].toDouble(),
        math.min(a0, math.min(a1, math.min(a2, a3))));
    output[1] = math.min(output[1].toDouble(),
        math.min(b0, math.min(b1, math.min(b2, b3))));
    output[2] = math.max(output[2].toDouble(),
        math.max(a0, math.max(a1, math.max(a2, a3))));
    output[3] = math.max(output[3].toDouble(),
        math.max(b0, math.max(b1, math.max(b2, b3))));
  }

  static List<double> inverseTransform(List<num> m) {
    final d = m[0] * m[3] - m[1] * m[2];
    return [
      (m[3] / d).toDouble(),
      (-m[1] / d).toDouble(),
      (-m[2] / d).toDouble(),
      (m[0] / d).toDouble(),
      ((m[2] * m[5] - m[4] * m[3]) / d).toDouble(),
      ((m[4] * m[1] - m[5] * m[0]) / d).toDouble(),
    ];
  }

  static void singularValueDecompose2dScale(
      List<num> matrix, List<num> output) {
    final m0 = matrix[0];
    final m1 = matrix[1];
    final m2 = matrix[2];
    final m3 = matrix[3];
    final a = m0 * m0 + m1 * m1;
    final b = m0 * m2 + m1 * m3;
    final c = m2 * m2 + m3 * m3;

    final first = (a + c) / 2;
    final second = math.sqrt(first * first - (a * c - b * b));
    output[0] = math.sqrt(first + second != 0 ? first + second : 1);
    output[1] = math.sqrt(first - second != 0 ? first - second : 1);
  }

  static List<double> normalizeRect(List<num> rect) {
    final r = rect.map((e) => e.toDouble()).toList();
    if (rect[0] > rect[2]) {
      r[0] = rect[2].toDouble();
      r[2] = rect[0].toDouble();
    }
    if (rect[1] > rect[3]) {
      r[1] = rect[3].toDouble();
      r[3] = rect[1].toDouble();
    }
    return r;
  }

  static List<double>? intersect(List<num> rect1, List<num> rect2) {
    final xLow = math.max(
      math.min(rect1[0], rect1[2]),
      math.min(rect2[0], rect2[2]),
    );
    final xHigh = math.min(
      math.max(rect1[0], rect1[2]),
      math.max(rect2[0], rect2[2]),
    );
    if (xLow > xHigh) {
      return null;
    }
    final yLow = math.max(
      math.min(rect1[1], rect1[3]),
      math.min(rect2[1], rect2[3]),
    );
    final yHigh = math.min(
      math.max(rect1[1], rect1[3]),
      math.max(rect2[1], rect2[3]),
    );
    if (yLow > yHigh) {
      return null;
    }

    return [
      xLow.toDouble(),
      yLow.toDouble(),
      xHigh.toDouble(),
      yHigh.toDouble()
    ];
  }

  static void pointBoundingBox(num x, num y, List<num> minMax) {
    minMax[0] = math.min(minMax[0], x);
    minMax[1] = math.min(minMax[1], y);
    minMax[2] = math.max(minMax[2], x);
    minMax[3] = math.max(minMax[3], y);
  }

  static void rectBoundingBox(
      num x0, num y0, num x1, num y1, List<num> minMax) {
    minMax[0] = math.min(minMax[0], math.min(x0, x1));
    minMax[1] = math.min(minMax[1], math.min(y0, y1));
    minMax[2] = math.max(minMax[2], math.max(x0, x1));
    minMax[3] = math.max(minMax[3], math.max(y0, y1));
  }

  static void _getExtremumOnCurve(
    num x0,
    num x1,
    num x2,
    num x3,
    num y0,
    num y1,
    num y2,
    num y3,
    num t,
    List<num> minMax,
  ) {
    if (t <= 0 || t >= 1) {
      return;
    }
    final mt = 1 - t;
    final tt = t * t;
    final ttt = tt * t;
    final x = mt * (mt * (mt * x0 + 3 * t * x1) + 3 * tt * x2) + ttt * x3;
    final y = mt * (mt * (mt * y0 + 3 * t * y1) + 3 * tt * y2) + ttt * y3;
    minMax[0] = math.min(minMax[0], x);
    minMax[1] = math.min(minMax[1], y);
    minMax[2] = math.max(minMax[2], x);
    minMax[3] = math.max(minMax[3], y);
  }

  static void _getExtremum(
    num x0,
    num x1,
    num x2,
    num x3,
    num y0,
    num y1,
    num y2,
    num y3,
    num a,
    num b,
    num c,
    List<num> minMax,
  ) {
    if (a.abs() < 1e-12) {
      if (b.abs() >= 1e-12) {
        _getExtremumOnCurve(x0, x1, x2, x3, y0, y1, y2, y3, -c / b, minMax);
      }
      return;
    }

    final delta = b * b - 4 * c * a;
    if (delta < 0) {
      return;
    }
    final sqrtDelta = math.sqrt(delta);
    final a2 = 2 * a;
    _getExtremumOnCurve(
        x0, x1, x2, x3, y0, y1, y2, y3, (-b + sqrtDelta) / a2, minMax);
    _getExtremumOnCurve(
        x0, x1, x2, x3, y0, y1, y2, y3, (-b - sqrtDelta) / a2, minMax);
  }

  static void bezierBoundingBox(
    num x0,
    num y0,
    num x1,
    num y1,
    num x2,
    num y2,
    num x3,
    num y3,
    List<num> minMax,
  ) {
    minMax[0] = math.min(minMax[0], math.min(x0, x3));
    minMax[1] = math.min(minMax[1], math.min(y0, y3));
    minMax[2] = math.max(minMax[2], math.max(x0, x3));
    minMax[3] = math.max(minMax[3], math.max(y0, y3));

    _getExtremum(
      x0,
      x1,
      x2,
      x3,
      y0,
      y1,
      y2,
      y3,
      3 * (-x0 + 3 * (x1 - x2) + x3),
      6 * (x0 - 2 * x1 + x2),
      3 * (x1 - x0),
      minMax,
    );
    _getExtremum(
      x0,
      x1,
      x2,
      x3,
      y0,
      y1,
      y2,
      y3,
      3 * (-y0 + 3 * (y1 - y2) + y3),
      6 * (y0 - 2 * y1 + y2),
      3 * (y1 - y0),
      minMax,
    );
  }
}

/// Returns a random identifier.
///
/// Mirrors PDF.js' `getUuid`: browsers expose `crypto.randomUUID()`, which
/// produces an RFC 4122 version 4 UUID; the same format is generated here from
/// a cryptographically secure source so the function also works outside the
/// browser.
String getUuid() {
  final random = math.Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  // Set the version (4) and the variant (RFC 4122) bits.
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((b) => hexNumbers[b]).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}
