// Copyright 2020 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Booklet options of [PrintParams].
class PrintBooklet {
  int binding = 0;
  int duplexMode = 0;
  int subsetFrom = 0;
  int subsetTo = -1;
}

/// Frozen enumerations exposed through `printParams.constants`.
abstract final class PrintParamsConstants {
  static const Map<String, int> bookletBindings = {
    'Left': 0,
    'Right': 1,
    'LeftTall': 2,
    'RightTall': 3,
  };
  static const Map<String, int> bookletDuplexMode = {
    'BothSides': 0,
    'FrontSideOnly': 1,
    'BasicSideOnly': 2,
  };
  static const Map<String, int> colorOverrides = {
    'auto': 0,
    'gray': 1,
    'mono': 2,
  };
  static const Map<String, int> fontPolicies = {
    'everyPage': 0,
    'jobStart': 1,
    'pageRange': 2,
  };
  static const Map<String, int> handling = {
    'none': 0,
    'fit': 1,
    'shrink': 2,
    'tileAll': 3,
    'tileLarge': 4,
    'nUp': 5,
    'booklet': 6,
  };
  static const Map<String, int> interactionLevel = {
    'automatic': 0,
    'full': 1,
    'silent': 2,
  };
  static const Map<String, int> nUpPageOrders = {
    'Horizontal': 0,
    'HorizontalReversed': 1,
    'Vertical': 2,
  };
  static const Map<String, int> printContents = {
    'doc': 0,
    'docAndComments': 1,
    'formFieldsOnly': 2,
  };
  static const Map<String, int> flagValues = {
    'applyOverPrint': 1,
    'applySoftProofSettings': 1 << 1,
    'applyWorkingColorSpaces': 1 << 2,
    'emitHalftones': 1 << 3,
    'emitPostScriptXObjects': 1 << 4,
    'emitFormsAsPSForms': 1 << 5,
    'maxJP2KRes': 1 << 6,
    'setPageSize': 1 << 7,
    'suppressBG': 1 << 8,
    'suppressCenter': 1 << 9,
    'suppressCJKFontSubst': 1 << 10,
    // Kept identical to pdf.js (which uses `1 << 1`, not `1 << 11`).
    'suppressCropClip': 1 << 1,
    'suppressRotate': 1 << 12,
    'suppressTransfer': 1 << 13,
    'suppressUCR': 1 << 14,
    'useTrapAnnots': 1 << 15,
    'usePrintersMarks': 1 << 16,
  };
  static const Map<String, int> rasterFlagValues = {
    'textToOutline': 1,
    'strokesToOutline': 1 << 1,
    'allowComplexClip': 1 << 2,
    'preserveOverprint': 1 << 3,
  };
  static const Map<String, int> subsets = {
    'all': 0,
    'even': 1,
    'odd': 2,
  };
  static const Map<String, int> tileMarks = {
    'none': 0,
    'west': 1,
    'east': 2,
  };
  static const Map<String, int> usages = {
    'auto': 0,
    'use': 1,
    'noUse': 2,
  };

  /// All the groups keyed by their JavaScript property name.
  static const Map<String, Map<String, int>> all = {
    'bookletBindings': bookletBindings,
    'bookletDuplexMode': bookletDuplexMode,
    'colorOverrides': colorOverrides,
    'fontPolicies': fontPolicies,
    'handling': handling,
    'interactionLevel': interactionLevel,
    'nUpPageOrders': nUpPageOrders,
    'printContents': printContents,
    'flagValues': flagValues,
    'rasterFlagValues': rasterFlagValues,
    'subsets': subsets,
    'tileMarks': tileMarks,
    'usages': usages,
  };
}

/// The Acrobat `PrintParams` object returned by `doc.getPrintParams()`.
class PrintParams {
  PrintParams({this.lastPage});

  bool binaryOk = true;

  int bitmapDPI = 150;

  final PrintBooklet booklet = PrintBooklet();

  int colorOverride = 0;

  String colorProfile = '';

  Map<String, Map<String, int>> get constants => PrintParamsConstants.all;

  bool downloadFarEastFonts = false;

  String fileName = '';

  int firstPage = 0;

  int flags = 0;

  int fontPolicy = 0;

  int gradientDPI = 150;

  int interactive = 1;

  /// Index of the last page to print.
  Object? lastPage;

  bool npUpAutoRotate = false;

  int npUpNumPagesH = 2;

  int npUpNumPagesV = 2;

  bool npUpPageBorder = false;

  int npUpPageOrder = 0;

  int pageHandling = 0;

  int pageSubset = 0;

  bool printAsImage = false;

  int printContent = 0;

  String printerName = '';

  int psLevel = 0;

  int rasterFlags = 0;

  bool reversePages = false;

  bool tileLabel = false;

  int tileMark = 0;

  int tileOverlap = 0;

  double tileScale = 1.0;

  int transparencyLevel = 75;

  int usePrinterCRD = 0;

  int useT1Conversion = 0;
}
