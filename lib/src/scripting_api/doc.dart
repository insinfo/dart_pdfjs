// Copyright 2020 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

// Member names intentionally match the PDF JavaScript API.
// ignore_for_file: non_constant_identifier_names

import 'dart:math' as math;

import '../shared/js_compat.dart';
import 'app_utils.dart';
import 'common.dart';
import 'constants.dart';
import 'event.dart';
import 'field.dart';
import 'pdf_object.dart';
import 'print_params.dart';
import 'proxy.dart';

const bool _docExternal = false;

/// `doc.info`: its properties are case insensitive and read-only.
class DocInfo with ScriptingValue {
  DocInfo(this._properties);

  final Map<String, Object?> _properties;

  @override
  Object? getProperty(String name) => _properties[name.toLowerCase()];

  @override
  bool setProperty(String name, Object? value) {
    throw StateError('doc.info.$name is read-only');
  }

  @override
  bool hasProperty(String name) => _properties.containsKey(name);

  @override
  bool deleteProperty(String name) {
    _properties.remove(name);
    return true;
  }

  @override
  List<String> ownKeys() => _properties.keys.toList();
}

/// The Acrobat `Doc` object.
///
/// In a script `doc === this`: the properties added to the document are the
/// global variables of the sandbox. Once [attachGlobalScope] has been called
/// (by `initSandbox`), the expandos of the document are those of the global
/// scope.
class Doc extends PDFObject with ScriptableObject {
  Doc(Map<String, Object?> data)
      : _baseURL = jsTruthy(data['baseURL']) ? data['baseURL'] : '',
        _metadata = jsTruthy(data['metadata']) ? data['metadata'] : '',
        _author = _string(data['Author']),
        _creator = _string(data['Creator']),
        _docID = jsTruthy(data['docID']) ? data['docID'] : <Object?>['', ''],
        _documentFileName = _string(data['filename']),
        _filesize = jsTruthy(data['filesize']) ? data['filesize'] : 0,
        _keywords = _string(data['Keywords']),
        _layout = _string(data['layout']),
        _numPages =
            jsTruthy(data['numPages']) ? jsToNumber(data['numPages']) : 1,
        _pageNum = jsTruthy(data['pageNum']) ? jsToNumber(data['pageNum']) : 0,
        _producer = _string(data['Producer']),
        _securityHandler = jsTruthy(data['EncryptFilterName'])
            ? data['EncryptFilterName']
            : null,
        _subject = _string(data['Subject']),
        _title = _string(data['Title']),
        _URL = _string(data['URL']),
        _zoom = jsTruthy(data['zoom']) ? data['zoom'] : 100,
        _actions = createActionsMap(actionsFromData(data['actions'])),
        _globalEval = data['globalEval'] is ScriptingGlobalEval
            ? data['globalEval']! as ScriptingGlobalEval
            : null,
        super(data) {
    final creationDate = _getDate(data['CreationDate']);
    _creationDate = jsTruthy(creationDate) ? creationDate : null;
    final modDate = _getDate(data['ModDate']);
    _modDate = jsTruthy(modDate) ? modDate : null;

    // info has case insensitive properties
    // and they're are read-only.
    _info = DocInfo(<String, Object?>{
      'title': _title,
      'author': _author,
      'authors':
          jsTruthy(data['authors']) ? data['authors'] : <Object?>[_author],
      'subject': _subject,
      'keywords': _keywords,
      'creator': _creator,
      'producer': _producer,
      'creationdate': _creationDate,
      'moddate': _modDate,
      'trapped': jsTruthy(data['Trapped']) ? data['Trapped'] : 'Unknown',
    });
  }

  static String _string(Object? value) =>
      jsTruthy(value) ? jsValueToString(value) : '';

  Map<num, Map<String, List<String>>>? _pageActions;

  Map<num, Map<String, List<String>>>? _otherPageActions;

  ScriptingValue? _globalScope;

  Object? _baseURL;
  bool _calculate = true;
  Object? _delay = false;
  Object? _dirty = false;
  Object? _disclosed = false;
  Object? _media;
  Object? _metadata;
  Object? _noautocomplete;
  Object? _nocache;
  Object? _spellDictionaryOrder = <Object?>[];
  Object? _spellLanguageOrder = <Object?>[];

  PrintParams? _printParams;
  final Map<String, WrappedObject<Field>> _fields =
      <String, WrappedObject<Field>>{};
  final List<String> _fieldNames = <String>[];

  final String _author;
  final String _creator;
  late final Object? _creationDate;
  final Object? _docID;
  final String _documentFileName;
  final Object? _filesize;
  final String _keywords;
  String _layout;
  late final Object? _modDate;
  int _numFields = 0;
  final num _numPages;
  num _pageNum;
  final String _producer;
  final Object? _securityHandler;
  final String _subject;
  final String _title;
  final String _URL;

  late final DocInfo _info;

  String _zoomType = ZoomType.none;
  final Object? _zoom;
  final Map<String, List<String>> _actions;
  final ScriptingGlobalEval? _globalEval;

  /// Whether the current script runs because of a user action
  /// (`_userActivation`).
  bool userActivation = false;

  /// `_disablePrinting`.
  bool disablePrinting = false;

  /// `_disableSaving`.
  bool disableSaving = false;

  /// The event dispatcher of the app (`_eventDispatcher`).
  EventDispatcher? eventDispatcher;

  void _send(Map<String, dynamic> data) {
    send?.call(data);
  }

  /// Makes [scope] the expandos of the document (`this._expandos =
  /// globalThis` in pdf.js).
  void attachGlobalScope(ScriptingValue scope) {
    _globalScope = scope;
  }

  @override
  bool hasExpando(String name) =>
      _globalScope?.hasProperty(name) ?? super.hasExpando(name);

  @override
  Object? getExpando(String name) {
    final scope = _globalScope;
    return scope == null ? super.getExpando(name) : scope.getProperty(name);
  }

  @override
  void setExpando(String name, Object? value) {
    final scope = _globalScope;
    if (scope == null) {
      super.setExpando(name, value);
    } else {
      scope.setProperty(name, value);
    }
  }

  @override
  void deleteExpando(String name) {
    final scope = _globalScope;
    if (scope == null) {
      super.deleteExpando(name);
    } else {
      scope.deleteProperty(name);
    }
  }

  @override
  Iterable<String> get expandoNames =>
      _globalScope?.ownKeys() ?? super.expandoNames;

  /// `_initActions`.
  void initActions() {
    for (final WrappedObject(:obj) in _fields.values.toList()) {
      // Some fields may have compute their values so we need to send them
      // to the view.
      final initialValue = obj.initialValue;
      if (jsTruthy(initialValue)) {
        _send(<String, dynamic>{
          'id': obj.id,
          'siblings': obj.siblings,
          'value': initialValue,
          'formattedValue': jsValueToString(obj.value),
        });
      }
    }

    const dontRun = <String>{
      'WillClose',
      'WillSave',
      'DidSave',
      'WillPrint',
      'DidPrint',
      'OpenAction',
    };
    // When a pdf has just been opened it doesn't really make sense
    // to save it: it's up to the user to decide if they want to do that.
    // A pdf can contain an action /FooBar which will trigger a save
    // even if there are no WillSave/DidSave (which are themselves triggered
    // after a save).
    disableSaving = true;
    for (final actionName in _actions.keys.toList()) {
      if (!dontRun.contains(actionName)) {
        runActions(actionName);
      }
    }
    runActions('OpenAction');
    disableSaving = false;
  }

  /// `_dispatchDocEvent`.
  void dispatchDocEvent(String? name) {
    switch (name) {
      case 'Open':
        disableSaving = true;
        runActions('OpenAction');
        disableSaving = false;
      case 'WillPrint':
        disablePrinting = true;
        try {
          runActions(name);
        } catch (error, stackTrace) {
          _send(serializeError(error, stackTrace));
        }
        _send(<String, dynamic>{'command': 'WillPrintFinished'});
        disablePrinting = false;
      case 'WillSave':
        disableSaving = true;
        runActions(name);
        disableSaving = false;
      default:
        runActions(name);
    }
  }

  /// `_dispatchPageEvent`.
  void dispatchPageEvent(
    String? name,
    Map<String, List<String>>? actions,
    num pageNumber,
  ) {
    if (name == 'PageOpen') {
      final pageActions = _pageActions ??= <num, Map<String, List<String>>>{};
      pageActions.putIfAbsent(pageNumber, () => createActionsMap(actions));
      _pageNum = pageNumber - 1;
    }

    for (final acts in [_pageActions, _otherPageActions]) {
      final scripts = acts?[pageNumber]?[name];
      if (scripts != null) {
        for (final action in scripts) {
          _eval(action);
        }
      }
    }
  }

  Object? _eval(String code) {
    final globalEval = _globalEval;
    if (globalEval == null) {
      throw UnsupportedError('No script evaluator');
    }
    return globalEval(code);
  }

  /// Runs the document actions named [name] (`_runActions`).
  void runActions(String? name) {
    final actions = _actions[name];
    if (actions == null) {
      return;
    }
    for (final action in actions) {
      try {
        _eval(action);
      } catch (error, stackTrace) {
        final serializedError = <String, dynamic>{
          ...serializeError(error, stackTrace),
        };
        serializedError['value'] = 'Error when executing "$name" for '
            'document\n${serializedError['value']}';
        _send(serializedError);
      }
    }
  }

  /// Adds a field to the document (`_addField`).
  void registerField(String name, WrappedObject<Field> field) {
    _fields[name] = field;
    _fieldNames.add(name);
    _numFields++;

    // Fields on a page can have PageOpen/PageClose actions.
    final po = field.obj.actions['PageOpen'];
    final pc = field.obj.actions['PageClose'];
    if (po != null || pc != null) {
      final otherPageActions =
          _otherPageActions ??= <num, Map<String, List<String>>>{};
      final page = field.obj.page;
      final actions = otherPageActions.putIfAbsent(
        (page is num ? page : jsToNumber(page)) + 1,
        makeMap<String, List<String>>,
      );
      if (po != null) {
        actions.putIfAbsent('PageOpen', makeArr<String>).addAll(po);
      }
      if (pc != null) {
        actions.putIfAbsent('PageClose', makeArr<String>).addAll(pc);
      }
    }
  }

  static Object? _getDate(Object? date) {
    // date format is D:YYYYMMDDHHmmSS[OHH'mm']
    if (date is! String || date.length < 15 || !date.startsWith('D:')) {
      return date;
    }

    final str = date.substring(2);
    final year = str.substring(0, 4);
    final month = str.substring(4, 6);
    final day = str.substring(6, 8);
    final hour = str.substring(8, 10);
    final minute = str.substring(10, 12);
    final o = str.length > 12 ? str[12] : '';
    String second;
    int offsetPos;
    if (o == 'Z' || o == '+' || o == '-') {
      second = '00';
      offsetPos = 12;
    } else {
      second = jsSubstring(str, 12, 14);
      offsetPos = 14;
    }
    final offset = jsSubstring(str, offsetPos).replaceAll("'", '');
    // Deviation: an invalid date is `null` (`Invalid Date` in JavaScript).
    return jsDateParse('$year-$month-${day}T$hour:$minute:$second$offset');
  }

  String get author => _author;

  set author(Object? _) => throw StateError('doc.author is read-only');

  Object? get baseURL => _baseURL;

  set baseURL(Object? baseURL) => _baseURL = baseURL;

  Object? get bookmarkRoot => null;

  set bookmarkRoot(Object? _) =>
      throw StateError('doc.bookmarkRoot is read-only');

  bool get calculate => _calculate;

  set calculate(Object? calculate) => _calculate = jsTruthy(calculate);

  String get creator => _creator;

  set creator(Object? _) => throw StateError('doc.creator is read-only');

  List<Object?> get dataObjects => <Object?>[];

  set dataObjects(Object? _) =>
      throw StateError('doc.dataObjects is read-only');

  Object? get delay => _delay;

  set delay(Object? delay) => _delay = delay;

  Object? get dirty => _dirty;

  set dirty(Object? dirty) => _dirty = dirty;

  Object? get disclosed => _disclosed;

  set disclosed(Object? disclosed) => _disclosed = disclosed;

  Object? get docID => _docID;

  set docID(Object? _) => throw StateError('doc.docID is read-only');

  String get documentFileName => _documentFileName;

  set documentFileName(Object? _) =>
      throw StateError('doc.documentFileName is read-only');

  bool get dynamicXFAForm => false;

  set dynamicXFAForm(Object? _) =>
      throw StateError('doc.dynamicXFAForm is read-only');

  /// According to the specification this should be `true` in non-Acrobat
  /// applications, however we ignore that to avoid bothering users with
  /// an `alert`-dialog on document load (see issue 15509).
  bool get external => _docExternal;

  set external(Object? _) => throw StateError('doc.external is read-only');

  Object? get filesize => _filesize;

  set filesize(Object? _) => throw StateError('doc.filesize is read-only');

  bool get hidden => false;

  set hidden(Object? _) => throw StateError('doc.hidden is read-only');

  Object? get hostContainer => null;

  set hostContainer(Object? _) =>
      throw StateError('doc.hostContainer is read-only');

  Object? get icons => null;

  set icons(Object? _) => throw StateError('doc.icons is read-only');

  DocInfo get info => _info;

  set info(Object? _) => throw StateError('doc.info is read-only');

  List<num> get innerAppWindowRect => <num>[0, 0, 0, 0];

  set innerAppWindowRect(Object? _) =>
      throw StateError('doc.innerAppWindowRect is read-only');

  List<num> get innerDocWindowRect => <num>[0, 0, 0, 0];

  set innerDocWindowRect(Object? _) =>
      throw StateError('doc.innerDocWindowRect is read-only');

  bool get isModal => false;

  set isModal(Object? _) => throw StateError('doc.isModal is read-only');

  String get keywords => _keywords;

  set keywords(Object? _) => throw StateError('doc.keywords is read-only');

  String get layout => _layout;

  set layout(Object? value) {
    if (!userActivation) {
      return;
    }
    userActivation = false;

    if (value is! String) {
      return;
    }

    var layout = value;
    if (layout != 'SinglePage' &&
        layout != 'OneColumn' &&
        layout != 'TwoColumnLeft' &&
        layout != 'TwoPageLeft' &&
        layout != 'TwoColumnRight' &&
        layout != 'TwoPageRight') {
      layout = 'SinglePage';
    }
    _send(<String, dynamic>{'command': 'layout', 'value': layout});
    _layout = layout;
  }

  Object? get media => _media;

  set media(Object? media) => _media = media;

  Object? get metadata => _metadata;

  set metadata(Object? metadata) => _metadata = metadata;

  Object? get modDate => _modDate;

  set modDate(Object? _) => throw StateError('doc.modDate is read-only');

  num get mouseX => 0;

  set mouseX(Object? _) => throw StateError('doc.mouseX is read-only');

  num get mouseY => 0;

  set mouseY(Object? _) => throw StateError('doc.mouseY is read-only');

  Object? get noautocomplete => _noautocomplete;

  set noautocomplete(Object? noautocomplete) =>
      _noautocomplete = noautocomplete;

  Object? get nocache => _nocache;

  set nocache(Object? nocache) => _nocache = nocache;

  int get numFields => _numFields;

  set numFields(Object? _) => throw StateError('doc.numFields is read-only');

  num get numPages => _numPages;

  set numPages(Object? _) => throw StateError('doc.numPages is read-only');

  int get numTemplates => 0;

  set numTemplates(Object? _) =>
      throw StateError('doc.numTemplates is read-only');

  List<num> get outerAppWindowRect => <num>[0, 0, 0, 0];

  set outerAppWindowRect(Object? _) =>
      throw StateError('doc.outerAppWindowRect is read-only');

  List<num> get outerDocWindowRect => <num>[0, 0, 0, 0];

  set outerDocWindowRect(Object? _) =>
      throw StateError('doc.outerDocWindowRect is read-only');

  num get pageNum => _pageNum;

  set pageNum(Object? value) {
    if (!userActivation) {
      return;
    }
    userActivation = false;

    if (value is! num || value < 0 || value >= _numPages) {
      return;
    }
    _send(<String, dynamic>{'command': 'page-num', 'value': value});
    _pageNum = value;
  }

  List<num> get pageWindowRect => <num>[0, 0, 0, 0];

  set pageWindowRect(Object? _) =>
      throw StateError('doc.pageWindowRect is read-only');

  String get path => '';

  set path(Object? _) => throw StateError('doc.path is read-only');

  bool get permStatusReady => true;

  set permStatusReady(Object? _) =>
      throw StateError('doc.permStatusReady is read-only');

  String get producer => _producer;

  set producer(Object? _) => throw StateError('doc.producer is read-only');

  bool get requiresFullSave => false;

  set requiresFullSave(Object? _) =>
      throw StateError('doc.requiresFullSave is read-only');

  Object? get securityHandler => _securityHandler;

  set securityHandler(Object? _) =>
      throw StateError('doc.securityHandler is read-only');

  List<Object?> get selectedAnnots => <Object?>[];

  set selectedAnnots(Object? _) =>
      throw StateError('doc.selectedAnnots is read-only');

  List<Object?> get sounds => <Object?>[];

  set sounds(Object? _) => throw StateError('doc.sounds is read-only');

  Object? get spellDictionaryOrder => _spellDictionaryOrder;

  set spellDictionaryOrder(Object? spellDictionaryOrder) =>
      _spellDictionaryOrder = spellDictionaryOrder;

  Object? get spellLanguageOrder => _spellLanguageOrder;

  set spellLanguageOrder(Object? spellLanguageOrder) =>
      _spellLanguageOrder = spellLanguageOrder;

  String get subject => _subject;

  set subject(Object? _) => throw StateError('doc.subject is read-only');

  List<Object?> get templates => <Object?>[];

  set templates(Object? _) => throw StateError('doc.templates is read-only');

  String get title => _title;

  set title(Object? _) => throw StateError('doc.title is read-only');

  String get URL => _URL;

  set URL(Object? _) => throw StateError('doc.URL is read-only');

  Object? get viewState => null;

  set viewState(Object? _) => throw StateError('doc.viewState is read-only');

  /// Always `undefined` in pdf.js (`_xfa` is never set).
  Object? get xfa => null;

  set xfa(Object? _) => throw StateError('doc.xfa is read-only');

  bool get XFAForeground => false;

  set XFAForeground(Object? _) =>
      throw StateError('doc.XFAForeground is read-only');

  String get zoomType => _zoomType;

  set zoomType(Object? type) {
    if (!userActivation) {
      return;
    }
    userActivation = false;

    if (type is! String) {
      return;
    }
    switch (type) {
      case ZoomType.none:
        _send(<String, dynamic>{'command': 'zoom', 'value': 1});
      case ZoomType.fitP:
        _send(<String, dynamic>{'command': 'zoom', 'value': 'page-fit'});
      case ZoomType.fitW:
        _send(<String, dynamic>{'command': 'zoom', 'value': 'page-width'});
      case ZoomType.fitH:
        _send(<String, dynamic>{'command': 'zoom', 'value': 'page-height'});
      case ZoomType.fitV:
        _send(<String, dynamic>{'command': 'zoom', 'value': 'auto'});
      case ZoomType.pref:
      case ZoomType.refW:
        break;
      default:
        return;
    }

    _zoomType = type;
  }

  Object? get zoom => _zoom;

  set zoom(Object? value) {
    if (!userActivation) {
      return;
    }
    userActivation = false;

    if (value is! num || value < 8.33 || value > 6400) {
      return;
    }

    _send(<String, dynamic>{'command': 'zoom', 'value': value / 100});
  }

  void addAnnot() {
    /* Not implemented */
  }

  void addField() {
    /* Not implemented */
  }

  void addIcon() {
    /* Not implemented */
  }

  void addLink() {
    /* Not implemented */
  }

  void addRecipientListCryptFilter() {
    /* Not implemented */
  }

  void addRequirement() {
    /* Not implemented */
  }

  void addScript() {
    /* Not implemented */
  }

  void addThumbnails() {
    /* Not implemented */
  }

  void addWatermarkFromFile() {
    /* Not implemented */
  }

  void addWatermarkFromText() {
    /* Not implemented */
  }

  void addWeblinks() {
    /* Not implemented */
  }

  void bringToFront() {
    /* Not implemented */
  }

  void closeDoc() {
    /* Not implemented */
  }

  void colorConvertPage() {
    /* Not implemented */
  }

  void createDataObject() {
    /* Not implemented */
  }

  void createTemplate() {
    /* Not implemented */
  }

  void deletePages() {
    /* Not implemented */
  }

  void deleteSound() {
    /* Not implemented */
  }

  void embedDocAsDataObject() {
    /* Not implemented */
  }

  void embedOutputIntent() {
    /* Not implemented */
  }

  void encryptForRecipients() {
    /* Not implemented */
  }

  void encryptUsingPolicy() {
    /* Not implemented */
  }

  void exportAsFDF() {
    /* Not implemented */
  }

  void exportAsFDFStr() {
    /* Not implemented */
  }

  void exportAsText() {
    /* Not implemented */
  }

  void exportAsXFDF() {
    /* Not implemented */
  }

  void exportAsXFDFStr() {
    /* Not implemented */
  }

  void exportDataObject() {
    /* Not implemented */
  }

  void exportXFAData() {
    /* Not implemented */
  }

  void extractPages() {
    /* Not implemented */
  }

  void flattenPages() {
    /* Not implemented */
  }

  void getAnnot() {
    /* TODO */
  }

  void getAnnots() {
    /* TODO */
  }

  void getAnnot3D() {
    /* Not implemented */
  }

  void getAnnots3D() {
    /* Not implemented */
  }

  void getColorConvertAction() {
    /* Not implemented */
  }

  void getDataObject() {
    /* Not implemented */
  }

  void getDataObjectContents() {
    /* Not implemented */
  }

  void getIcon() {
    /* Not implemented */
  }

  void getLegalWarnings() {
    /* Not implemented */
  }

  void getLinks() {
    /* Not implemented */
  }

  void getOCGs() {
    /* Not implemented */
  }

  void getOCGOrder() {
    /* Not implemented */
  }

  void getPageBox() {
    /* TODO */
  }

  void getPageLabel() {
    /* TODO */
  }

  void getPageNthWord() {
    /* TODO or not  */
  }

  void getPageNthWordQuads() {
    /* TODO or not  */
  }

  void getPageNumWords() {
    /* TODO or not */
  }

  void getPageRotation() {
    /* TODO */
  }

  void getPageTransition() {
    /* Not implemented */
  }

  void getSound() {
    /* Not implemented */
  }

  void getTemplate() {
    /* Not implemented */
  }

  void getURL() {
    /* Not implemented because unsafe */
  }

  void gotoNamedDest() {
    /* TODO */
  }

  void importAnFDF() {
    /* Not implemented */
  }

  void importAnXFDF() {
    /* Not implemented */
  }

  void importDataObject() {
    /* Not implemented */
  }

  void importIcon() {
    /* Not implemented */
  }

  void importSound() {
    /* Not implemented */
  }

  void importTextData() {
    /* Not implemented */
  }

  void importXFAData() {
    /* Not implemented */
  }

  void insertPages() {
    /* Not implemented */
  }

  void mailDoc() {
    /* TODO or not */
  }

  void mailForm() {
    /* TODO or not */
  }

  void movePage() {
    /* Not implemented */
  }

  void newPage() {
    /* Not implemented */
  }

  void openDataObject() {
    /* Not implemented */
  }

  void removeDataObject() {
    /* Not implemented */
  }

  void removeField() {
    /* TODO or not */
  }

  void removeIcon() {
    /* Not implemented */
  }

  void removeLinks() {
    /* Not implemented */
  }

  void removeRequirement() {
    /* Not implemented */
  }

  void removeScript() {
    /* Not implemented */
  }

  void removeTemplate() {
    /* Not implemented */
  }

  void removeThumbnails() {
    /* Not implemented */
  }

  void removeWeblinks() {
    /* Not implemented */
  }

  void replacePages() {
    /* Not implemented */
  }

  void saveAs() {
    /* Not implemented */
  }

  void scroll() {
    /* TODO */
  }

  void selectPageNthWord() {
    /* TODO */
  }

  void setAction() {
    /* TODO */
  }

  void setDataObjectContents() {
    /* Not implemented */
  }

  void setOCGOrder() {
    /* Not implemented */
  }

  void setPageAction() {
    /* TODO */
  }

  void setPageBoxes() {
    /* Not implemented */
  }

  void setPageLabels() {
    /* Not implemented */
  }

  void setPageRotations() {
    /* TODO */
  }

  void setPageTabOrder() {
    /* Not implemented */
  }

  void setPageTransitions() {
    /* Not implemented */
  }

  void spawnPageFromTemplate() {
    /* Not implemented */
  }

  void submitForm() {
    /* TODO or not */
  }

  void syncAnnotScan() {
    /* Not implemented */
  }

  void calculateNow() {
    eventDispatcher?.calculateNow();
  }

  /// Gets a field (`_getField`): [cName] is either the full name of the
  /// field, a suffix of it, or `suffix#n` for the n-th child of the field.
  WrappedObject<Field>? getFieldObject(Object? cName) {
    var name = jsIsObject(cName) ? jsGetProperty(cName, 'cName') : cName;
    if (name is! String) {
      throw ArgumentError('Invalid field name: must be a string');
    }
    final searchedField = _fields[name];
    if (searchedField != null) {
      return searchedField;
    }

    final parts = name.split('#');
    var childIndex = double.nan;
    if (parts.length == 2) {
      childIndex = jsParseFloat(parts[1]).floorToDouble();
      name = parts[0];
    }

    for (final MapEntry(key: fieldName, value: field) in _fields.entries) {
      if (fieldName.endsWith(name)) {
        var result = field;
        if (!childIndex.isNaN) {
          final children = getChildren(fieldName);
          if (childIndex < 0 || childIndex >= children.length) {
            childIndex = 0;
          }
          if (childIndex < children.length) {
            result = children[childIndex.toInt()];
          }
        }
        _fields[name] = result;
        return result;
      }
    }

    return null;
  }

  /// Gets the (wrapped) field named [cName], see [getFieldObject].
  ScriptingProxy? getField(Object? cName) => getFieldObject(cName)?.wrapped;

  static final RegExp _childPattern = RegExp(r'^\.[^.]+$');

  /// Children of foo.bar are foo.bar.oof, foo.bar.rab
  /// but not foo.bar.oof.FOO.
  List<WrappedObject<Field>> getChildren(String fieldName) {
    final len = fieldName.length;
    final children = <WrappedObject<Field>>[];
    for (final MapEntry(key: name, value: field) in _fields.entries) {
      if (name.startsWith(fieldName)) {
        final finalPart = name.substring(len);
        if (_childPattern.hasMatch(finalPart)) {
          children.add(field);
        }
      }
    }
    return children;
  }

  /// Get all the descendants which have a value.
  List<ScriptingProxy> getTerminalChildren(String fieldName) {
    final children = <ScriptingProxy>[];
    final len = fieldName.length;
    for (final MapEntry(key: name, value: field) in _fields.entries) {
      if (name.startsWith(fieldName)) {
        final finalPart = name.substring(len);
        if (field.obj.hasValue &&
            (finalPart.isEmpty || finalPart.startsWith('.'))) {
          children.add(field.wrapped);
        }
      }
    }
    return children;
  }

  String? getNthFieldName(Object? nIndex) {
    final index = jsIsObject(nIndex) ? jsGetProperty(nIndex, 'nIndex') : nIndex;
    if (index is! num) {
      throw ArgumentError('Invalid field index: must be a number');
    }
    if (0 <= index && index < numFields) {
      return _fieldNames[index.truncate()];
    }
    return null;
  }

  Object? getNthTemplate() => null;

  PrintParams getPrintParams() =>
      _printParams ??= PrintParams(lastPage: _numPages - 1);

  void print([
    Object? bUI = true,
    Object? nStart = 0,
    Object? nEnd = -1,
    Object? bSilent = false,
    Object? bShrinkToFit = false,
    Object? bPrintAsImage = false,
    Object? bReverse = false,
    Object? bAnnotations = true,
    Object? printParams,
  ]) {
    if (disablePrinting || !userActivation) {
      return;
    }
    userActivation = false;

    if (jsTruthy(bUI) && jsIsObject(bUI)) {
      nStart = jsGetProperty(bUI, 'nStart');
      nEnd = jsGetProperty(bUI, 'nEnd');
      bSilent = jsGetProperty(bUI, 'bSilent');
      bShrinkToFit = jsGetProperty(bUI, 'bShrinkToFit');
      bPrintAsImage = jsGetProperty(bUI, 'bPrintAsImage');
      bReverse = jsGetProperty(bUI, 'bReverse');
      bAnnotations = jsGetProperty(bUI, 'bAnnotations');
      printParams = jsGetProperty(bUI, 'printParams');
      bUI = jsGetProperty(bUI, 'bUI');
    }

    // TODO: for now just use nStart and nEnd
    // so need to see how to deal with the other params
    // (if possible)
    if (printParams is PrintParams) {
      nStart = printParams.firstPage;
      nEnd = printParams.lastPage;
    } else if (jsTruthy(printParams)) {
      nStart = jsGetProperty(printParams, 'firstPage');
      nEnd = jsGetProperty(printParams, 'lastPage');
    }

    final start = nStart is num ? math.max(0, jsTrunc(nStart)) : 0;

    final end = nEnd is num ? math.max(0, jsTrunc(nEnd)) : -1;

    _send(<String, dynamic>{'command': 'print', 'start': start, 'end': end});
  }

  void resetForm([Object? aFields]) {
    // Handle the case resetForm({ aFields: ... })
    if (jsTruthy(aFields) && jsIsObject(aFields) && aFields is! List) {
      aFields = jsGetProperty(aFields, 'aFields');
    }

    if (jsTruthy(aFields) && aFields is! List) {
      aFields = <Object?>[aFields];
    }

    var mustCalculate = false;
    List<WrappedObject<Field>>? fieldsToReset;
    if (aFields is List) {
      fieldsToReset = <WrappedObject<Field>>[];
      for (final fieldName in aFields) {
        if (!jsTruthy(fieldName)) {
          continue;
        }
        if (fieldName is! String) {
          // In Acrobat if a fieldName is not a string all the fields are reset.
          fieldsToReset = null;
          break;
        }
        final field = getFieldObject(fieldName);
        if (field == null) {
          continue;
        }
        fieldsToReset!.add(field);
        mustCalculate = true;
      }
    }

    if (fieldsToReset == null) {
      fieldsToReset = _fields.values.toList();
      mustCalculate = _fields.isNotEmpty;
    }

    for (final field in fieldsToReset) {
      field.obj.value = field.obj.defaultValue;
      _send(<String, dynamic>{
        'id': field.obj.id,
        'siblings': field.obj.siblings,
        'value': field.obj.defaultValue,
        'formattedValue': null,
        'selRange': const <num>[0, 0],
      });
    }

    if (mustCalculate) {
      calculateNow();
    }
  }

  @override
  late final Map<String, ScriptingMember> scriptingMembers =
      _buildScriptingMembers();

  Map<String, ScriptingMember> _buildScriptingMembers() {
    ScriptingMember accessor(
      Object? Function() getter,
      void Function(Object? value) setter,
    ) =>
        ScriptingMember.accessor(getter, setter);
    Object? arg(List<Object?> args, int i) => scriptingArg(args, i);

    return <String, ScriptingMember>{
      'author': accessor(() => author, (v) => author = v),
      'baseURL': accessor(() => baseURL, (v) => baseURL = v),
      'bookmarkRoot': accessor(() => bookmarkRoot, (v) => bookmarkRoot = v),
      'calculate': accessor(() => calculate, (v) => calculate = v),
      'creator': accessor(() => creator, (v) => creator = v),
      'dataObjects': accessor(() => dataObjects, (v) => dataObjects = v),
      'delay': accessor(() => delay, (v) => delay = v),
      'dirty': accessor(() => dirty, (v) => dirty = v),
      'disclosed': accessor(() => disclosed, (v) => disclosed = v),
      'docID': accessor(() => docID, (v) => docID = v),
      'documentFileName':
          accessor(() => documentFileName, (v) => documentFileName = v),
      'dynamicXFAForm':
          accessor(() => dynamicXFAForm, (v) => dynamicXFAForm = v),
      'external': accessor(() => external, (v) => external = v),
      'filesize': accessor(() => filesize, (v) => filesize = v),
      'hidden': accessor(() => hidden, (v) => hidden = v),
      'hostContainer': accessor(() => hostContainer, (v) => hostContainer = v),
      'icons': accessor(() => icons, (v) => icons = v),
      'info': accessor(() => info, (v) => info = v),
      'innerAppWindowRect':
          accessor(() => innerAppWindowRect, (v) => innerAppWindowRect = v),
      'innerDocWindowRect':
          accessor(() => innerDocWindowRect, (v) => innerDocWindowRect = v),
      'isModal': accessor(() => isModal, (v) => isModal = v),
      'keywords': accessor(() => keywords, (v) => keywords = v),
      'layout': accessor(() => layout, (v) => layout = v),
      'media': accessor(() => media, (v) => media = v),
      'metadata': accessor(() => metadata, (v) => metadata = v),
      'modDate': accessor(() => modDate, (v) => modDate = v),
      'mouseX': accessor(() => mouseX, (v) => mouseX = v),
      'mouseY': accessor(() => mouseY, (v) => mouseY = v),
      'noautocomplete':
          accessor(() => noautocomplete, (v) => noautocomplete = v),
      'nocache': accessor(() => nocache, (v) => nocache = v),
      'numFields': accessor(() => numFields, (v) => numFields = v),
      'numPages': accessor(() => numPages, (v) => numPages = v),
      'numTemplates': accessor(() => numTemplates, (v) => numTemplates = v),
      'outerAppWindowRect':
          accessor(() => outerAppWindowRect, (v) => outerAppWindowRect = v),
      'outerDocWindowRect':
          accessor(() => outerDocWindowRect, (v) => outerDocWindowRect = v),
      'pageNum': accessor(() => pageNum, (v) => pageNum = v),
      'pageWindowRect':
          accessor(() => pageWindowRect, (v) => pageWindowRect = v),
      'path': accessor(() => path, (v) => path = v),
      'permStatusReady':
          accessor(() => permStatusReady, (v) => permStatusReady = v),
      'producer': accessor(() => producer, (v) => producer = v),
      'requiresFullSave':
          accessor(() => requiresFullSave, (v) => requiresFullSave = v),
      'securityHandler':
          accessor(() => securityHandler, (v) => securityHandler = v),
      'selectedAnnots':
          accessor(() => selectedAnnots, (v) => selectedAnnots = v),
      'sounds': accessor(() => sounds, (v) => sounds = v),
      'spellDictionaryOrder': accessor(
        () => spellDictionaryOrder,
        (v) => spellDictionaryOrder = v,
      ),
      'spellLanguageOrder':
          accessor(() => spellLanguageOrder, (v) => spellLanguageOrder = v),
      'subject': accessor(() => subject, (v) => subject = v),
      'templates': accessor(() => templates, (v) => templates = v),
      'title': accessor(() => title, (v) => title = v),
      'URL': accessor(() => URL, (v) => URL = v),
      'viewState': accessor(() => viewState, (v) => viewState = v),
      'xfa': accessor(() => xfa, (v) => xfa = v),
      'XFAForeground': accessor(() => XFAForeground, (v) => XFAForeground = v),
      'zoomType': accessor(() => zoomType, (v) => zoomType = v),
      'zoom': accessor(() => zoom, (v) => zoom = v),
      'addAnnot': ScriptingMember.action(addAnnot),
      'addField': ScriptingMember.action(addField),
      'addIcon': ScriptingMember.action(addIcon),
      'addLink': ScriptingMember.action(addLink),
      'addRecipientListCryptFilter':
          ScriptingMember.action(addRecipientListCryptFilter),
      'addRequirement': ScriptingMember.action(addRequirement),
      'addScript': ScriptingMember.action(addScript),
      'addThumbnails': ScriptingMember.action(addThumbnails),
      'addWatermarkFromFile': ScriptingMember.action(addWatermarkFromFile),
      'addWatermarkFromText': ScriptingMember.action(addWatermarkFromText),
      'addWeblinks': ScriptingMember.action(addWeblinks),
      'bringToFront': ScriptingMember.action(bringToFront),
      'closeDoc': ScriptingMember.action(closeDoc),
      'colorConvertPage': ScriptingMember.action(colorConvertPage),
      'createDataObject': ScriptingMember.action(createDataObject),
      'createTemplate': ScriptingMember.action(createTemplate),
      'deletePages': ScriptingMember.action(deletePages),
      'deleteSound': ScriptingMember.action(deleteSound),
      'embedDocAsDataObject': ScriptingMember.action(embedDocAsDataObject),
      'embedOutputIntent': ScriptingMember.action(embedOutputIntent),
      'encryptForRecipients': ScriptingMember.action(encryptForRecipients),
      'encryptUsingPolicy': ScriptingMember.action(encryptUsingPolicy),
      'exportAsFDF': ScriptingMember.action(exportAsFDF),
      'exportAsFDFStr': ScriptingMember.action(exportAsFDFStr),
      'exportAsText': ScriptingMember.action(exportAsText),
      'exportAsXFDF': ScriptingMember.action(exportAsXFDF),
      'exportAsXFDFStr': ScriptingMember.action(exportAsXFDFStr),
      'exportDataObject': ScriptingMember.action(exportDataObject),
      'exportXFAData': ScriptingMember.action(exportXFAData),
      'extractPages': ScriptingMember.action(extractPages),
      'flattenPages': ScriptingMember.action(flattenPages),
      'getAnnot': ScriptingMember.action(getAnnot),
      'getAnnots': ScriptingMember.action(getAnnots),
      'getAnnot3D': ScriptingMember.action(getAnnot3D),
      'getAnnots3D': ScriptingMember.action(getAnnots3D),
      'getColorConvertAction': ScriptingMember.action(getColorConvertAction),
      'getDataObject': ScriptingMember.action(getDataObject),
      'getDataObjectContents': ScriptingMember.action(getDataObjectContents),
      'getIcon': ScriptingMember.action(getIcon),
      'getLegalWarnings': ScriptingMember.action(getLegalWarnings),
      'getLinks': ScriptingMember.action(getLinks),
      'getOCGs': ScriptingMember.action(getOCGs),
      'getOCGOrder': ScriptingMember.action(getOCGOrder),
      'getPageBox': ScriptingMember.action(getPageBox),
      'getPageLabel': ScriptingMember.action(getPageLabel),
      'getPageNthWord': ScriptingMember.action(getPageNthWord),
      'getPageNthWordQuads': ScriptingMember.action(getPageNthWordQuads),
      'getPageNumWords': ScriptingMember.action(getPageNumWords),
      'getPageRotation': ScriptingMember.action(getPageRotation),
      'getPageTransition': ScriptingMember.action(getPageTransition),
      'getSound': ScriptingMember.action(getSound),
      'getTemplate': ScriptingMember.action(getTemplate),
      'getURL': ScriptingMember.action(getURL),
      'gotoNamedDest': ScriptingMember.action(gotoNamedDest),
      'importAnFDF': ScriptingMember.action(importAnFDF),
      'importAnXFDF': ScriptingMember.action(importAnXFDF),
      'importDataObject': ScriptingMember.action(importDataObject),
      'importIcon': ScriptingMember.action(importIcon),
      'importSound': ScriptingMember.action(importSound),
      'importTextData': ScriptingMember.action(importTextData),
      'importXFAData': ScriptingMember.action(importXFAData),
      'insertPages': ScriptingMember.action(insertPages),
      'mailDoc': ScriptingMember.action(mailDoc),
      'mailForm': ScriptingMember.action(mailForm),
      'movePage': ScriptingMember.action(movePage),
      'newPage': ScriptingMember.action(newPage),
      'openDataObject': ScriptingMember.action(openDataObject),
      'removeDataObject': ScriptingMember.action(removeDataObject),
      'removeField': ScriptingMember.action(removeField),
      'removeIcon': ScriptingMember.action(removeIcon),
      'removeLinks': ScriptingMember.action(removeLinks),
      'removeRequirement': ScriptingMember.action(removeRequirement),
      'removeScript': ScriptingMember.action(removeScript),
      'removeTemplate': ScriptingMember.action(removeTemplate),
      'removeThumbnails': ScriptingMember.action(removeThumbnails),
      'removeWeblinks': ScriptingMember.action(removeWeblinks),
      'replacePages': ScriptingMember.action(replacePages),
      'saveAs': ScriptingMember.action(saveAs),
      'scroll': ScriptingMember.action(scroll),
      'selectPageNthWord': ScriptingMember.action(selectPageNthWord),
      'setAction': ScriptingMember.action(setAction),
      'setDataObjectContents': ScriptingMember.action(setDataObjectContents),
      'setOCGOrder': ScriptingMember.action(setOCGOrder),
      'setPageAction': ScriptingMember.action(setPageAction),
      'setPageBoxes': ScriptingMember.action(setPageBoxes),
      'setPageLabels': ScriptingMember.action(setPageLabels),
      'setPageRotations': ScriptingMember.action(setPageRotations),
      'setPageTabOrder': ScriptingMember.action(setPageTabOrder),
      'setPageTransitions': ScriptingMember.action(setPageTransitions),
      'spawnPageFromTemplate': ScriptingMember.action(spawnPageFromTemplate),
      'submitForm': ScriptingMember.action(submitForm),
      'syncAnnotScan': ScriptingMember.action(syncAnnotScan),
      'calculateNow': ScriptingMember.action(calculateNow),
      'getField': ScriptingMember.method((args) => getField(arg(args, 0))),
      'getNthFieldName': ScriptingMember.method(
        (args) => getNthFieldName(arg(args, 0)),
      ),
      'getNthTemplate': ScriptingMember.method((_) => getNthTemplate()),
      'getPrintParams': ScriptingMember.method((_) => getPrintParams()),
      'print': ScriptingMember.method((args) {
        print(
          args.isNotEmpty ? args[0] : true,
          args.length > 1 ? args[1] : 0,
          args.length > 2 ? args[2] : -1,
          args.length > 3 ? args[3] : false,
          args.length > 4 ? args[4] : false,
          args.length > 5 ? args[5] : false,
          args.length > 6 ? args[6] : false,
          args.length > 7 ? args[7] : true,
          arg(args, 8),
        );
        return null;
      }),
      'resetForm': ScriptingMember.method((args) {
        resetForm(arg(args, 0));
        return null;
      }),
    };
  }
}
