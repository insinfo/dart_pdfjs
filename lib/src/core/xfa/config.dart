// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'dart:math' as math;

import '../../shared/js_compat.dart';
import '../../shared/util.dart';
import 'namespaces.dart';
import 'utils.dart';
import 'xfa_object.dart';

final int _nsId = NamespaceIds.config.id;

class Acrobat extends XFAObject {
  Acrobat(XFAAttributes attributes)
      : super(_nsId, 'acrobat', hasChildren: true) {
    this['acrobat7'] = null;
    this['autoSave'] = null;
    this['common'] = null;
    this['validate'] = null;
    this['validateApprovalSignatures'] = null;
    this['submitUrl'] = XFAObjectArray<SubmitUrl>();
  }

  Acrobat7? get acrobat7 => prop('acrobat7');
  AutoSave? get autoSave => prop('autoSave');
  Common? get common => prop('common');
  Validate? get validate => prop('validate');
  ValidateApprovalSignatures? get validateApprovalSignatures =>
      prop('validateApprovalSignatures');
  XFAObjectArray<SubmitUrl> get submitUrl => prop('submitUrl');

  @override
  Acrobat $createInstance() => Acrobat(XFAAttributes());
}

class Acrobat7 extends XFAObject {
  Acrobat7(XFAAttributes attributes)
      : super(_nsId, 'acrobat7', hasChildren: true) {
    this['dynamicRender'] = null;
  }

  DynamicRender? get dynamicRender => prop('dynamicRender');

  @override
  Acrobat7 $createInstance() => Acrobat7(XFAAttributes());
}

class ADBE_JSConsole extends OptionObject {
  ADBE_JSConsole(XFAAttributes attributes)
      : super(_nsId, 'ADBE_JSConsole', ['delegate', 'Enable', 'Disable']);

  @override
  ADBE_JSConsole $createInstance() => ADBE_JSConsole(XFAAttributes());
}

class ADBE_JSDebugger extends OptionObject {
  ADBE_JSDebugger(XFAAttributes attributes)
      : super(_nsId, 'ADBE_JSDebugger', ['delegate', 'Enable', 'Disable']);

  @override
  ADBE_JSDebugger $createInstance() => ADBE_JSDebugger(XFAAttributes());
}

class AddSilentPrint extends Option01 {
  AddSilentPrint(XFAAttributes attributes) : super(_nsId, 'addSilentPrint');

  @override
  AddSilentPrint $createInstance() => AddSilentPrint(XFAAttributes());
}

class AddViewerPreferences extends Option01 {
  AddViewerPreferences(XFAAttributes attributes)
      : super(_nsId, 'addViewerPreferences');

  @override
  AddViewerPreferences $createInstance() =>
      AddViewerPreferences(XFAAttributes());
}

class AdjustData extends Option10 {
  AdjustData(XFAAttributes attributes) : super(_nsId, 'adjustData');

  @override
  AdjustData $createInstance() => AdjustData(XFAAttributes());
}

class AdobeExtensionLevel extends IntegerObject {
  AdobeExtensionLevel(XFAAttributes attributes)
      : super(_nsId, 'adobeExtensionLevel', 0, (n) => n >= 1 && n <= 8);

  @override
  AdobeExtensionLevel $createInstance() => AdobeExtensionLevel(XFAAttributes());
}

class Agent extends XFAObject {
  Agent(XFAAttributes attributes) : super(_nsId, 'agent', hasChildren: true) {
    this['name'] = attributes['name']?.trim() ?? '';
    this['common'] = XFAObjectArray<Common>();
  }

  String get name => prop('name');
  XFAObjectArray<Common> get common => prop('common');

  @override
  Agent $createInstance() => Agent(XFAAttributes());
}

class AlwaysEmbed extends ContentObject {
  AlwaysEmbed(XFAAttributes attributes) : super(_nsId, 'alwaysEmbed');

  @override
  AlwaysEmbed $createInstance() => AlwaysEmbed(XFAAttributes());
}

class Amd extends StringObject {
  Amd(XFAAttributes attributes) : super(_nsId, 'amd');

  @override
  Amd $createInstance() => Amd(XFAAttributes());
}

class Area extends XFAObject {
  Area(XFAAttributes attributes) : super(_nsId, 'area') {
    this['level'] = getInteger(
        data: attributes['level'],
        defaultValue: 0,
        validate: (n) => n >= 1 && n <= 3);
    this['name'] = getStringOption(attributes['name'], [
      '',
      'barcode',
      'coreinit',
      'deviceDriver',
      'font',
      'general',
      'layout',
      'merge',
      'script',
      'signature',
      'sourceSet',
      'templateCache',
    ]);
  }

  int get level => prop('level');
  String get name => prop('name');

  @override
  Area $createInstance() => Area(XFAAttributes());
}

class Attributes extends OptionObject {
  Attributes(XFAAttributes attributes)
      : super(_nsId, 'attributes', ['preserve', 'delegate', 'ignore']);

  @override
  Attributes $createInstance() => Attributes(XFAAttributes());
}

class AutoSave extends OptionObject {
  AutoSave(XFAAttributes attributes)
      : super(_nsId, 'autoSave', ['disabled', 'enabled']);

  @override
  AutoSave $createInstance() => AutoSave(XFAAttributes());
}

class Base extends StringObject {
  Base(XFAAttributes attributes) : super(_nsId, 'base');

  @override
  Base $createInstance() => Base(XFAAttributes());
}

class BatchOutput extends XFAObject {
  BatchOutput(XFAAttributes attributes) : super(_nsId, 'batchOutput') {
    this['format'] = getStringOption(attributes['format'], [
      'none',
      'concat',
      'zip',
      'zipCompress',
    ]);
  }

  String get format => prop('format');

  @override
  BatchOutput $createInstance() => BatchOutput(XFAAttributes());
}

class BehaviorOverride extends ContentObject {
  BehaviorOverride(XFAAttributes attributes) : super(_nsId, 'behaviorOverride');

  @override
  BehaviorOverride $createInstance() => BehaviorOverride(XFAAttributes());

  @override
  void $finalize() {
    $content = Map<String, String>.fromEntries(
      ($content as String)
          .trim()
          .split(RegExp(r'\s+'))
          .where((x) => x.contains(':'))
          .map((x) {
        final i = x.indexOf(':');
        final rest = x.substring(i + 1);
        final j = rest.indexOf(':');
        return MapEntry(
            x.substring(0, i), j == -1 ? rest : rest.substring(0, j));
      }),
    );
  }
}

class Cache extends XFAObject {
  Cache(XFAAttributes attributes) : super(_nsId, 'cache', hasChildren: true) {
    this['templateCache'] = null;
  }

  TemplateCache? get templateCache => prop('templateCache');

  @override
  Cache $createInstance() => Cache(XFAAttributes());
}

class Change extends Option01 {
  Change(XFAAttributes attributes) : super(_nsId, 'change');

  @override
  Change $createInstance() => Change(XFAAttributes());
}

class Common extends XFAObject {
  Common(XFAAttributes attributes) : super(_nsId, 'common', hasChildren: true) {
    this['data'] = null;
    this['locale'] = null;
    this['localeSet'] = null;
    this['messaging'] = null;
    this['suppressBanner'] = null;
    this['template'] = null;
    this['validationMessaging'] = null;
    this['versionControl'] = null;
    this['log'] = XFAObjectArray<Log>();
  }

  Data? get data => prop('data');
  Locale? get locale => prop('locale');
  LocaleSet? get localeSet => prop('localeSet');
  Messaging? get messaging => prop('messaging');
  SuppressBanner? get suppressBanner => prop('suppressBanner');
  Template? get template => prop('template');
  ValidationMessaging? get validationMessaging => prop('validationMessaging');
  VersionControl? get versionControl => prop('versionControl');
  XFAObjectArray<Log> get log => prop('log');

  @override
  Common $createInstance() => Common(XFAAttributes());
}

class Compress extends XFAObject {
  Compress(XFAAttributes attributes) : super(_nsId, 'compress') {
    this['scope'] =
        getStringOption(attributes['scope'], ['imageOnly', 'document']);
  }

  String get scope => prop('scope');

  @override
  Compress $createInstance() => Compress(XFAAttributes());
}

class CompressLogicalStructure extends Option01 {
  CompressLogicalStructure(XFAAttributes attributes)
      : super(_nsId, 'compressLogicalStructure');

  @override
  CompressLogicalStructure $createInstance() =>
      CompressLogicalStructure(XFAAttributes());
}

class CompressObjectStream extends Option10 {
  CompressObjectStream(XFAAttributes attributes)
      : super(_nsId, 'compressObjectStream');

  @override
  CompressObjectStream $createInstance() =>
      CompressObjectStream(XFAAttributes());
}

class Compression extends XFAObject {
  Compression(XFAAttributes attributes)
      : super(_nsId, 'compression', hasChildren: true) {
    this['compressLogicalStructure'] = null;
    this['compressObjectStream'] = null;
    this['level'] = null;
    this['type'] = null;
  }

  CompressLogicalStructure? get compressLogicalStructure =>
      prop('compressLogicalStructure');
  CompressObjectStream? get compressObjectStream =>
      prop('compressObjectStream');
  Level? get level => prop('level');
  Type? get type => prop('type');

  @override
  Compression $createInstance() => Compression(XFAAttributes());
}

class Config extends XFAObject {
  Config(XFAAttributes attributes) : super(_nsId, 'config', hasChildren: true) {
    this['acrobat'] = null;
    this['present'] = null;
    this['trace'] = null;
    this['agent'] = XFAObjectArray<Agent>();
  }

  Acrobat? get acrobat => prop('acrobat');
  Present? get present => prop('present');
  Trace? get trace => prop('trace');
  XFAObjectArray<Agent> get agent => prop('agent');

  @override
  Config $createInstance() => Config(XFAAttributes());
}

class Conformance extends OptionObject {
  Conformance(XFAAttributes attributes)
      : super(_nsId, 'conformance', ['A', 'B']);

  @override
  Conformance $createInstance() => Conformance(XFAAttributes());
}

class ContentCopy extends Option01 {
  ContentCopy(XFAAttributes attributes) : super(_nsId, 'contentCopy');

  @override
  ContentCopy $createInstance() => ContentCopy(XFAAttributes());
}

class Copies extends IntegerObject {
  Copies(XFAAttributes attributes) : super(_nsId, 'copies', 1, (n) => n >= 1);

  @override
  Copies $createInstance() => Copies(XFAAttributes());
}

class Creator extends StringObject {
  Creator(XFAAttributes attributes) : super(_nsId, 'creator');

  @override
  Creator $createInstance() => Creator(XFAAttributes());
}

class CurrentPage extends IntegerObject {
  CurrentPage(XFAAttributes attributes)
      : super(_nsId, 'currentPage', 0, (n) => n >= 0);

  @override
  CurrentPage $createInstance() => CurrentPage(XFAAttributes());
}

class Data extends XFAObject {
  Data(XFAAttributes attributes) : super(_nsId, 'data', hasChildren: true) {
    this['adjustData'] = null;
    this['attributes'] = null;
    this['incrementalLoad'] = null;
    this['outputXSL'] = null;
    this['range'] = null;
    this['record'] = null;
    this['startNode'] = null;
    this['uri'] = null;
    this['window'] = null;
    this['xsl'] = null;
    this['excludeNS'] = XFAObjectArray<ExcludeNS>();
    this['transform'] = XFAObjectArray<Transform>();
  }

  AdjustData? get adjustData => prop('adjustData');
  Attributes? get attributes => prop('attributes');
  IncrementalLoad? get incrementalLoad => prop('incrementalLoad');
  OutputXSL? get outputXSL => prop('outputXSL');
  Range? get range => prop('range');
  Record? get record => prop('record');
  StartNode? get startNode => prop('startNode');
  Uri? get uri => prop('uri');
  Window? get window => prop('window');
  Xsl? get xsl => prop('xsl');
  XFAObjectArray<ExcludeNS> get excludeNS => prop('excludeNS');
  XFAObjectArray<Transform> get transform => prop('transform');

  @override
  Data $createInstance() => Data(XFAAttributes());
}

class Debug extends XFAObject {
  Debug(XFAAttributes attributes) : super(_nsId, 'debug', hasChildren: true) {
    this['uri'] = null;
  }

  Uri? get uri => prop('uri');

  @override
  Debug $createInstance() => Debug(XFAAttributes());
}

class DefaultTypeface extends ContentObject {
  DefaultTypeface(XFAAttributes attributes) : super(_nsId, 'defaultTypeface') {
    this['writingScript'] = getStringOption(attributes['writingScript'], [
      '*',
      'Arabic',
      'Cyrillic',
      'EastEuropeanRoman',
      'Greek',
      'Hebrew',
      'Japanese',
      'Korean',
      'Roman',
      'SimplifiedChinese',
      'Thai',
      'TraditionalChinese',
      'Vietnamese',
    ]);
  }

  String get writingScript => prop('writingScript');

  @override
  DefaultTypeface $createInstance() => DefaultTypeface(XFAAttributes());
}

class Destination extends OptionObject {
  Destination(XFAAttributes attributes)
      : super(_nsId, 'destination', [
          'pdf',
          'pcl',
          'ps',
          'webClient',
          'zpl',
        ]);

  @override
  Destination $createInstance() => Destination(XFAAttributes());
}

class DocumentAssembly extends Option01 {
  DocumentAssembly(XFAAttributes attributes) : super(_nsId, 'documentAssembly');

  @override
  DocumentAssembly $createInstance() => DocumentAssembly(XFAAttributes());
}

class Driver extends XFAObject {
  Driver(XFAAttributes attributes) : super(_nsId, 'driver', hasChildren: true) {
    this['name'] = attributes['name']?.trim() ?? '';
    this['fontInfo'] = null;
    this['xdc'] = null;
  }

  String get name => prop('name');
  FontInfo? get fontInfo => prop('fontInfo');
  Xdc? get xdc => prop('xdc');

  @override
  Driver $createInstance() => Driver(XFAAttributes());
}

class DuplexOption extends OptionObject {
  DuplexOption(XFAAttributes attributes)
      : super(_nsId, 'duplexOption', [
          'simplex',
          'duplexFlipLongEdge',
          'duplexFlipShortEdge',
        ]);

  @override
  DuplexOption $createInstance() => DuplexOption(XFAAttributes());
}

class DynamicRender extends OptionObject {
  DynamicRender(XFAAttributes attributes)
      : super(_nsId, 'dynamicRender', ['forbidden', 'required']);

  @override
  DynamicRender $createInstance() => DynamicRender(XFAAttributes());
}

class Embed extends Option01 {
  Embed(XFAAttributes attributes) : super(_nsId, 'embed');

  @override
  Embed $createInstance() => Embed(XFAAttributes());
}

class Encrypt extends Option01 {
  Encrypt(XFAAttributes attributes) : super(_nsId, 'encrypt');

  @override
  Encrypt $createInstance() => Encrypt(XFAAttributes());
}

class Encryption extends XFAObject {
  Encryption(XFAAttributes attributes)
      : super(_nsId, 'encryption', hasChildren: true) {
    this['encrypt'] = null;
    this['encryptionLevel'] = null;
    this['permissions'] = null;
  }

  Encrypt? get encrypt => prop('encrypt');
  EncryptionLevel? get encryptionLevel => prop('encryptionLevel');
  Permissions? get permissions => prop('permissions');

  @override
  Encryption $createInstance() => Encryption(XFAAttributes());
}

class EncryptionLevel extends OptionObject {
  EncryptionLevel(XFAAttributes attributes)
      : super(_nsId, 'encryptionLevel', ['40bit', '128bit']);

  @override
  EncryptionLevel $createInstance() => EncryptionLevel(XFAAttributes());
}

class Enforce extends StringObject {
  Enforce(XFAAttributes attributes) : super(_nsId, 'enforce');

  @override
  Enforce $createInstance() => Enforce(XFAAttributes());
}

class Equate extends XFAObject {
  Equate(XFAAttributes attributes) : super(_nsId, 'equate') {
    this['force'] = getInteger(
        data: attributes['force'], defaultValue: 1, validate: (n) => n == 0);
    this['from'] = attributes['from'] ?? '';
    this['to'] = attributes['to'] ?? '';
  }

  int get force => prop('force');
  String get from => prop('from');
  String get to => prop('to');

  @override
  Equate $createInstance() => Equate(XFAAttributes());
}

class EquateRange extends XFAObject {
  EquateRange(XFAAttributes attributes) : super(_nsId, 'equateRange') {
    this['from'] = attributes['from'] ?? '';
    this['to'] = attributes['to'] ?? '';
    this['_unicodeRange'] = attributes['unicodeRange'] ?? '';
  }

  String get from => prop('from');
  String get to => prop('to');

  @override
  EquateRange $createInstance() => EquateRange(XFAAttributes());

  List<List<int>>? _unicodeRanges;

  List<List<int>> get unicodeRange {
    if (_unicodeRanges != null) {
      return _unicodeRanges!;
    }
    final ranges = <List<int>>[];
    final unicodeRegex = RegExp(r'U\+([0-9a-fA-F]+)');
    final unicodeRange = this['_unicodeRange'] as String;
    for (final item in unicodeRange
        .split(',')
        .map((x) => x.trim())
        .where((x) => x.isNotEmpty)) {
      final range = item.split('-').take(2).map((x) {
        final found = unicodeRegex.firstMatch(x);
        if (found == null) {
          return 0;
        }
        return int.parse(found.group(1)!, radix: 16);
      }).toList();
      if (range.length == 1) {
        range.add(range[0]);
      }
      ranges.add(range);
    }
    return _unicodeRanges = ranges;
  }
}

class Exclude extends ContentObject {
  Exclude(XFAAttributes attributes) : super(_nsId, 'exclude');

  @override
  Exclude $createInstance() => Exclude(XFAAttributes());

  @override
  void $finalize() {
    $content = ($content as String)
        .trim()
        .split(RegExp(r'\s+'))
        .where(
          (x) =>
              x.isNotEmpty &&
              [
                'calculate',
                'close',
                'enter',
                'exit',
                'initialize',
                'ready',
                'validate',
              ].contains(x),
        )
        .toList();
  }
}

class ExcludeNS extends StringObject {
  ExcludeNS(XFAAttributes attributes) : super(_nsId, 'excludeNS');

  @override
  ExcludeNS $createInstance() => ExcludeNS(XFAAttributes());
}

class FlipLabel extends OptionObject {
  FlipLabel(XFAAttributes attributes)
      : super(_nsId, 'flipLabel', ['usePrinterSetting', 'on', 'off']);

  @override
  FlipLabel $createInstance() => FlipLabel(XFAAttributes());
}

class FontInfo extends XFAObject {
  FontInfo(XFAAttributes attributes)
      : super(_nsId, 'fontInfo', hasChildren: true) {
    this['embed'] = null;
    this['map'] = null;
    this['subsetBelow'] = null;
    this['alwaysEmbed'] = XFAObjectArray<AlwaysEmbed>();
    this['defaultTypeface'] = XFAObjectArray<DefaultTypeface>();
    this['neverEmbed'] = XFAObjectArray<NeverEmbed>();
  }

  Embed? get embed => prop('embed');
  MapElement? get map => prop('map');
  SubsetBelow? get subsetBelow => prop('subsetBelow');
  XFAObjectArray<AlwaysEmbed> get alwaysEmbed => prop('alwaysEmbed');
  XFAObjectArray<DefaultTypeface> get defaultTypeface =>
      prop('defaultTypeface');
  XFAObjectArray<NeverEmbed> get neverEmbed => prop('neverEmbed');

  @override
  FontInfo $createInstance() => FontInfo(XFAAttributes());
}

class FormFieldFilling extends Option01 {
  FormFieldFilling(XFAAttributes attributes) : super(_nsId, 'formFieldFilling');

  @override
  FormFieldFilling $createInstance() => FormFieldFilling(XFAAttributes());
}

class GroupParent extends StringObject {
  GroupParent(XFAAttributes attributes) : super(_nsId, 'groupParent');

  @override
  GroupParent $createInstance() => GroupParent(XFAAttributes());
}

class IfEmpty extends OptionObject {
  IfEmpty(XFAAttributes attributes)
      : super(_nsId, 'ifEmpty', [
          'dataValue',
          'dataGroup',
          'ignore',
          'remove',
        ]);

  @override
  IfEmpty $createInstance() => IfEmpty(XFAAttributes());
}

class IncludeXDPContent extends StringObject {
  IncludeXDPContent(XFAAttributes attributes)
      : super(_nsId, 'includeXDPContent');

  @override
  IncludeXDPContent $createInstance() => IncludeXDPContent(XFAAttributes());
}

class IncrementalLoad extends OptionObject {
  IncrementalLoad(XFAAttributes attributes)
      : super(_nsId, 'incrementalLoad', ['none', 'forwardOnly']);

  @override
  IncrementalLoad $createInstance() => IncrementalLoad(XFAAttributes());
}

class IncrementalMerge extends Option01 {
  IncrementalMerge(XFAAttributes attributes) : super(_nsId, 'incrementalMerge');

  @override
  IncrementalMerge $createInstance() => IncrementalMerge(XFAAttributes());
}

class Interactive extends Option01 {
  Interactive(XFAAttributes attributes) : super(_nsId, 'interactive');

  @override
  Interactive $createInstance() => Interactive(XFAAttributes());
}

class Jog extends OptionObject {
  Jog(XFAAttributes attributes)
      : super(_nsId, 'jog', ['usePrinterSetting', 'none', 'pageSet']);

  @override
  Jog $createInstance() => Jog(XFAAttributes());
}

class LabelPrinter extends XFAObject {
  LabelPrinter(XFAAttributes attributes)
      : super(_nsId, 'labelPrinter', hasChildren: true) {
    this['name'] =
        getStringOption(attributes['name'], ['zpl', 'dpl', 'ipl', 'tcpl']);
    this['batchOutput'] = null;
    this['flipLabel'] = null;
    this['fontInfo'] = null;
    this['xdc'] = null;
  }

  String get name => prop('name');
  BatchOutput? get batchOutput => prop('batchOutput');
  FlipLabel? get flipLabel => prop('flipLabel');
  FontInfo? get fontInfo => prop('fontInfo');
  Xdc? get xdc => prop('xdc');

  @override
  LabelPrinter $createInstance() => LabelPrinter(XFAAttributes());
}

class Layout extends OptionObject {
  Layout(XFAAttributes attributes)
      : super(_nsId, 'layout', ['paginate', 'panel']);

  @override
  Layout $createInstance() => Layout(XFAAttributes());
}

class Level extends IntegerObject {
  Level(XFAAttributes attributes) : super(_nsId, 'level', 0, (n) => n > 0);

  @override
  Level $createInstance() => Level(XFAAttributes());
}

class Linearized extends Option01 {
  Linearized(XFAAttributes attributes) : super(_nsId, 'linearized');

  @override
  Linearized $createInstance() => Linearized(XFAAttributes());
}

class Locale extends StringObject {
  Locale(XFAAttributes attributes) : super(_nsId, 'locale');

  @override
  Locale $createInstance() => Locale(XFAAttributes());
}

class LocaleSet extends StringObject {
  LocaleSet(XFAAttributes attributes) : super(_nsId, 'localeSet');

  @override
  LocaleSet $createInstance() => LocaleSet(XFAAttributes());
}

class Log extends XFAObject {
  Log(XFAAttributes attributes) : super(_nsId, 'log', hasChildren: true) {
    this['mode'] = null;
    this['threshold'] = null;
    this['to'] = null;
    this['uri'] = null;
  }

  Mode? get mode => prop('mode');
  Threshold? get threshold => prop('threshold');
  To? get to => prop('to');
  Uri? get uri => prop('uri');

  @override
  Log $createInstance() => Log(XFAAttributes());
}

class MapElement extends XFAObject {
  MapElement(XFAAttributes attributes)
      : super(_nsId, 'map', hasChildren: true) {
    this['equate'] = XFAObjectArray<Equate>();
    this['equateRange'] = XFAObjectArray<EquateRange>();
  }

  XFAObjectArray<Equate> get equate => prop('equate');
  XFAObjectArray<EquateRange> get equateRange => prop('equateRange');

  @override
  MapElement $createInstance() => MapElement(XFAAttributes());
}

class MediumInfo extends XFAObject {
  MediumInfo(XFAAttributes attributes)
      : super(_nsId, 'mediumInfo', hasChildren: true) {
    this['map'] = null;
  }

  MapElement? get map => prop('map');

  @override
  MediumInfo $createInstance() => MediumInfo(XFAAttributes());
}

class Message extends XFAObject {
  Message(XFAAttributes attributes)
      : super(_nsId, 'message', hasChildren: true) {
    this['msgId'] = null;
    this['severity'] = null;
  }

  MsgId? get msgId => prop('msgId');
  Severity? get severity => prop('severity');

  @override
  Message $createInstance() => Message(XFAAttributes());
}

class Messaging extends XFAObject {
  Messaging(XFAAttributes attributes)
      : super(_nsId, 'messaging', hasChildren: true) {
    this['message'] = XFAObjectArray<Message>();
  }

  XFAObjectArray<Message> get message => prop('message');

  @override
  Messaging $createInstance() => Messaging(XFAAttributes());
}

class Mode extends OptionObject {
  Mode(XFAAttributes attributes)
      : super(_nsId, 'mode', ['append', 'overwrite']);

  @override
  Mode $createInstance() => Mode(XFAAttributes());
}

class ModifyAnnots extends Option01 {
  ModifyAnnots(XFAAttributes attributes) : super(_nsId, 'modifyAnnots');

  @override
  ModifyAnnots $createInstance() => ModifyAnnots(XFAAttributes());
}

class MsgId extends IntegerObject {
  MsgId(XFAAttributes attributes) : super(_nsId, 'msgId', 1, (n) => n >= 1);

  @override
  MsgId $createInstance() => MsgId(XFAAttributes());
}

class NameAttr extends StringObject {
  NameAttr(XFAAttributes attributes) : super(_nsId, 'nameAttr');

  @override
  NameAttr $createInstance() => NameAttr(XFAAttributes());
}

class NeverEmbed extends ContentObject {
  NeverEmbed(XFAAttributes attributes) : super(_nsId, 'neverEmbed');

  @override
  NeverEmbed $createInstance() => NeverEmbed(XFAAttributes());
}

class NumberOfCopies extends IntegerObject {
  NumberOfCopies(XFAAttributes attributes)
      : super(_nsId, 'numberOfCopies', null, (n) => n >= 2 && n <= 5);

  @override
  NumberOfCopies $createInstance() => NumberOfCopies(XFAAttributes());
}

class OpenAction extends XFAObject {
  OpenAction(XFAAttributes attributes)
      : super(_nsId, 'openAction', hasChildren: true) {
    this['destination'] = null;
  }

  Destination? get destination => prop('destination');

  @override
  OpenAction $createInstance() => OpenAction(XFAAttributes());
}

class Output extends XFAObject {
  Output(XFAAttributes attributes) : super(_nsId, 'output', hasChildren: true) {
    this['to'] = null;
    this['type'] = null;
    this['uri'] = null;
  }

  To? get to => prop('to');
  Type? get type => prop('type');
  Uri? get uri => prop('uri');

  @override
  Output $createInstance() => Output(XFAAttributes());
}

class OutputBin extends StringObject {
  OutputBin(XFAAttributes attributes) : super(_nsId, 'outputBin');

  @override
  OutputBin $createInstance() => OutputBin(XFAAttributes());
}

class OutputXSL extends XFAObject {
  OutputXSL(XFAAttributes attributes)
      : super(_nsId, 'outputXSL', hasChildren: true) {
    this['uri'] = null;
  }

  Uri? get uri => prop('uri');

  @override
  OutputXSL $createInstance() => OutputXSL(XFAAttributes());
}

class Overprint extends OptionObject {
  Overprint(XFAAttributes attributes)
      : super(_nsId, 'overprint', ['none', 'both', 'draw', 'field']);

  @override
  Overprint $createInstance() => Overprint(XFAAttributes());
}

class Packets extends StringObject {
  Packets(XFAAttributes attributes) : super(_nsId, 'packets');

  @override
  Packets $createInstance() => Packets(XFAAttributes());

  @override
  void $finalize() {
    if ($content == '*') {
      return;
    }
    $content = ($content as String)
        .trim()
        .split(RegExp(r'\s+'))
        .where(
          (x) => ['config', 'datasets', 'template', 'xfdf', 'xslt'].contains(x),
        )
        .toList();
  }
}

class PageOffset extends XFAObject {
  PageOffset(XFAAttributes attributes) : super(_nsId, 'pageOffset') {
    this['x'] = getIntegerOr(
        data: attributes['x'],
        defaultValue: 'useXDCSetting',
        validate: (n) => true);
    this['y'] = getIntegerOr(
        data: attributes['y'],
        defaultValue: 'useXDCSetting',
        validate: (n) => true);
  }

  Object? get x => prop('x');
  Object? get y => prop('y');

  @override
  PageOffset $createInstance() => PageOffset(XFAAttributes());
}

class PageRange extends StringObject {
  PageRange(XFAAttributes attributes) : super(_nsId, 'pageRange');

  @override
  PageRange $createInstance() => PageRange(XFAAttributes());

  @override
  void $finalize() {
    final numbers = ($content as String)
        .trim()
        .split(RegExp(r'\s+'))
        .map(jsParseInt)
        .toList();
    final ranges = <List<double>>[];
    for (var i = 0, ii = numbers.length; i < ii; i += 2) {
      ranges.add(numbers.sublist(i, math.min(i + 2, ii)));
    }
    $content = ranges;
  }
}

class Pagination extends OptionObject {
  Pagination(XFAAttributes attributes)
      : super(_nsId, 'pagination', [
          'simplex',
          'duplexShortEdge',
          'duplexLongEdge',
        ]);

  @override
  Pagination $createInstance() => Pagination(XFAAttributes());
}

class PaginationOverride extends OptionObject {
  PaginationOverride(XFAAttributes attributes)
      : super(_nsId, 'paginationOverride', [
          'none',
          'forceDuplex',
          'forceDuplexLongEdge',
          'forceDuplexShortEdge',
          'forceSimplex',
        ]);

  @override
  PaginationOverride $createInstance() => PaginationOverride(XFAAttributes());
}

class Part extends IntegerObject {
  Part(XFAAttributes attributes) : super(_nsId, 'part', 1, (n) => false);

  @override
  Part $createInstance() => Part(XFAAttributes());
}

class Pcl extends XFAObject {
  Pcl(XFAAttributes attributes) : super(_nsId, 'pcl', hasChildren: true) {
    this['name'] = attributes['name'] ?? '';
    this['batchOutput'] = null;
    this['fontInfo'] = null;
    this['jog'] = null;
    this['mediumInfo'] = null;
    this['outputBin'] = null;
    this['pageOffset'] = null;
    this['staple'] = null;
    this['xdc'] = null;
  }

  String get name => prop('name');
  BatchOutput? get batchOutput => prop('batchOutput');
  FontInfo? get fontInfo => prop('fontInfo');
  Jog? get jog => prop('jog');
  MediumInfo? get mediumInfo => prop('mediumInfo');
  OutputBin? get outputBin => prop('outputBin');
  PageOffset? get pageOffset => prop('pageOffset');
  Staple? get staple => prop('staple');
  Xdc? get xdc => prop('xdc');

  @override
  Pcl $createInstance() => Pcl(XFAAttributes());
}

class Pdf extends XFAObject {
  Pdf(XFAAttributes attributes) : super(_nsId, 'pdf', hasChildren: true) {
    this['name'] = attributes['name'] ?? '';
    this['adobeExtensionLevel'] = null;
    this['batchOutput'] = null;
    this['compression'] = null;
    this['creator'] = null;
    this['encryption'] = null;
    this['fontInfo'] = null;
    this['interactive'] = null;
    this['linearized'] = null;
    this['openAction'] = null;
    this['pdfa'] = null;
    this['producer'] = null;
    this['renderPolicy'] = null;
    this['scriptModel'] = null;
    this['silentPrint'] = null;
    this['submitFormat'] = null;
    this['tagged'] = null;
    this['version'] = null;
    this['viewerPreferences'] = null;
    this['xdc'] = null;
  }

  String get name => prop('name');
  AdobeExtensionLevel? get adobeExtensionLevel => prop('adobeExtensionLevel');
  BatchOutput? get batchOutput => prop('batchOutput');
  Compression? get compression => prop('compression');
  Creator? get creator => prop('creator');
  Encryption? get encryption => prop('encryption');
  FontInfo? get fontInfo => prop('fontInfo');
  Interactive? get interactive => prop('interactive');
  Linearized? get linearized => prop('linearized');
  OpenAction? get openAction => prop('openAction');
  Pdfa? get pdfa => prop('pdfa');
  Producer? get producer => prop('producer');
  RenderPolicy? get renderPolicy => prop('renderPolicy');
  ScriptModel? get scriptModel => prop('scriptModel');
  SilentPrint? get silentPrint => prop('silentPrint');
  SubmitFormat? get submitFormat => prop('submitFormat');
  Tagged? get tagged => prop('tagged');
  Version? get version => prop('version');
  ViewerPreferences? get viewerPreferences => prop('viewerPreferences');
  Xdc? get xdc => prop('xdc');

  @override
  Pdf $createInstance() => Pdf(XFAAttributes());
}

class Pdfa extends XFAObject {
  Pdfa(XFAAttributes attributes) : super(_nsId, 'pdfa', hasChildren: true) {
    this['amd'] = null;
    this['conformance'] = null;
    this['includeXDPContent'] = null;
    this['part'] = null;
  }

  Amd? get amd => prop('amd');
  Conformance? get conformance => prop('conformance');
  IncludeXDPContent? get includeXDPContent => prop('includeXDPContent');
  Part? get part_ => prop('part');

  @override
  Pdfa $createInstance() => Pdfa(XFAAttributes());
}

class Permissions extends XFAObject {
  Permissions(XFAAttributes attributes)
      : super(_nsId, 'permissions', hasChildren: true) {
    this['accessibleContent'] = null;
    this['change'] = null;
    this['contentCopy'] = null;
    this['documentAssembly'] = null;
    this['formFieldFilling'] = null;
    this['modifyAnnots'] = null;
    this['plaintextMetadata'] = null;
    this['print'] = null;
    this['printHighQuality'] = null;
  }

  XFAObject? get accessibleContent => prop('accessibleContent');
  Change? get change => prop('change');
  ContentCopy? get contentCopy => prop('contentCopy');
  DocumentAssembly? get documentAssembly => prop('documentAssembly');
  FormFieldFilling? get formFieldFilling => prop('formFieldFilling');
  ModifyAnnots? get modifyAnnots => prop('modifyAnnots');
  PlaintextMetadata? get plaintextMetadata => prop('plaintextMetadata');
  Print? get print => prop('print');
  PrintHighQuality? get printHighQuality => prop('printHighQuality');

  @override
  Permissions $createInstance() => Permissions(XFAAttributes());
}

class PickTrayByPDFSize extends Option01 {
  PickTrayByPDFSize(XFAAttributes attributes)
      : super(_nsId, 'pickTrayByPDFSize');

  @override
  PickTrayByPDFSize $createInstance() => PickTrayByPDFSize(XFAAttributes());
}

class Picture extends StringObject {
  Picture(XFAAttributes attributes) : super(_nsId, 'picture');

  @override
  Picture $createInstance() => Picture(XFAAttributes());

  // TODO: check the validity of the picture clause.
  // See page 1150 in the spec.
}

class PlaintextMetadata extends Option01 {
  PlaintextMetadata(XFAAttributes attributes)
      : super(_nsId, 'plaintextMetadata');

  @override
  PlaintextMetadata $createInstance() => PlaintextMetadata(XFAAttributes());
}

class Presence extends OptionObject {
  Presence(XFAAttributes attributes)
      : super(_nsId, 'presence', [
          'preserve',
          'dissolve',
          'dissolveStructure',
          'ignore',
          'remove',
        ]);

  @override
  Presence $createInstance() => Presence(XFAAttributes());
}

class Present extends XFAObject {
  Present(XFAAttributes attributes)
      : super(_nsId, 'present', hasChildren: true) {
    this['behaviorOverride'] = null;
    this['cache'] = null;
    this['common'] = null;
    this['copies'] = null;
    this['destination'] = null;
    this['incrementalMerge'] = null;
    this['layout'] = null;
    this['output'] = null;
    this['overprint'] = null;
    this['pagination'] = null;
    this['paginationOverride'] = null;
    this['script'] = null;
    this['validate'] = null;
    this['xdp'] = null;
    this['driver'] = XFAObjectArray<Driver>();
    this['labelPrinter'] = XFAObjectArray<LabelPrinter>();
    this['pcl'] = XFAObjectArray<Pcl>();
    this['pdf'] = XFAObjectArray<Pdf>();
    this['ps'] = XFAObjectArray<Ps>();
    this['submitUrl'] = XFAObjectArray<SubmitUrl>();
    this['webClient'] = XFAObjectArray<WebClient>();
    this['zpl'] = XFAObjectArray<Zpl>();
  }

  BehaviorOverride? get behaviorOverride => prop('behaviorOverride');
  Cache? get cache => prop('cache');
  Common? get common => prop('common');
  Copies? get copies => prop('copies');
  Destination? get destination => prop('destination');
  IncrementalMerge? get incrementalMerge => prop('incrementalMerge');
  Layout? get layout => prop('layout');
  Output? get output => prop('output');
  Overprint? get overprint => prop('overprint');
  Pagination? get pagination => prop('pagination');
  PaginationOverride? get paginationOverride => prop('paginationOverride');
  Script? get script => prop('script');
  Validate? get validate => prop('validate');
  Xdp? get xdp => prop('xdp');
  XFAObjectArray<Driver> get driver => prop('driver');
  XFAObjectArray<LabelPrinter> get labelPrinter => prop('labelPrinter');
  XFAObjectArray<Pcl> get pcl => prop('pcl');
  XFAObjectArray<Pdf> get pdf => prop('pdf');
  XFAObjectArray<Ps> get ps => prop('ps');
  XFAObjectArray<SubmitUrl> get submitUrl => prop('submitUrl');
  XFAObjectArray<WebClient> get webClient => prop('webClient');
  XFAObjectArray<Zpl> get zpl => prop('zpl');

  @override
  Present $createInstance() => Present(XFAAttributes());
}

class Print extends Option01 {
  Print(XFAAttributes attributes) : super(_nsId, 'print');

  @override
  Print $createInstance() => Print(XFAAttributes());
}

class PrintHighQuality extends Option01 {
  PrintHighQuality(XFAAttributes attributes) : super(_nsId, 'printHighQuality');

  @override
  PrintHighQuality $createInstance() => PrintHighQuality(XFAAttributes());
}

class PrintScaling extends OptionObject {
  PrintScaling(XFAAttributes attributes)
      : super(_nsId, 'printScaling', ['appdefault', 'noScaling']);

  @override
  PrintScaling $createInstance() => PrintScaling(XFAAttributes());
}

class PrinterName extends StringObject {
  PrinterName(XFAAttributes attributes) : super(_nsId, 'printerName');

  @override
  PrinterName $createInstance() => PrinterName(XFAAttributes());
}

class Producer extends StringObject {
  Producer(XFAAttributes attributes) : super(_nsId, 'producer');

  @override
  Producer $createInstance() => Producer(XFAAttributes());
}

class Ps extends XFAObject {
  Ps(XFAAttributes attributes) : super(_nsId, 'ps', hasChildren: true) {
    this['name'] = attributes['name'] ?? '';
    this['batchOutput'] = null;
    this['fontInfo'] = null;
    this['jog'] = null;
    this['mediumInfo'] = null;
    this['outputBin'] = null;
    this['staple'] = null;
    this['xdc'] = null;
  }

  String get name => prop('name');
  BatchOutput? get batchOutput => prop('batchOutput');
  FontInfo? get fontInfo => prop('fontInfo');
  Jog? get jog => prop('jog');
  MediumInfo? get mediumInfo => prop('mediumInfo');
  OutputBin? get outputBin => prop('outputBin');
  Staple? get staple => prop('staple');
  Xdc? get xdc => prop('xdc');

  @override
  Ps $createInstance() => Ps(XFAAttributes());
}

class Range extends ContentObject {
  Range(XFAAttributes attributes) : super(_nsId, 'range');

  @override
  Range $createInstance() => Range(XFAAttributes());

  @override
  void $finalize() {
    $content = ($content as String)
        .split(',')
        .take(2)
        .map((range) => range.split('-').map((x) => jsParseInt(x.trim())))
        .where((range) => range.every((x) => !x.isNaN))
        .map((range) {
      final values = range.map((x) => x.toInt()).toList();
      if (values.length == 1) {
        values.add(values[0]);
      }
      return values;
    }).toList();
  }
}

class Record extends ContentObject {
  Record(XFAAttributes attributes) : super(_nsId, 'record');

  @override
  Record $createInstance() => Record(XFAAttributes());

  @override
  void $finalize() {
    $content = ($content as String).trim();
    final n = jsParseInt($content as String);
    if (!n.isNaN && n >= 0) {
      $content = n.toInt();
    }
  }
}

class Relevant extends ContentObject {
  Relevant(XFAAttributes attributes) : super(_nsId, 'relevant');

  @override
  Relevant $createInstance() => Relevant(XFAAttributes());

  @override
  void $finalize() {
    $content = ($content as String).trim().split(RegExp(r'\s+'));
  }
}

class Rename extends ContentObject {
  Rename(XFAAttributes attributes) : super(_nsId, 'rename');

  @override
  Rename $createInstance() => Rename(XFAAttributes());

  @override
  void $finalize() {
    final content = ($content as String).trim();
    $content = content;
    // String must be a XFA name: same as XML one except that there
    // is no colon.
    if (content.toLowerCase().startsWith('xml') ||
        RegExp(r'[\p{L}_][\p{L}\d._\p{M}-]*', unicode: true)
            .hasMatch(content)) {
      warn('XFA - Rename: invalid XFA name');
    }
  }
}

class RenderPolicy extends OptionObject {
  RenderPolicy(XFAAttributes attributes)
      : super(_nsId, 'renderPolicy', ['server', 'client']);

  @override
  RenderPolicy $createInstance() => RenderPolicy(XFAAttributes());
}

class RunScripts extends OptionObject {
  RunScripts(XFAAttributes attributes)
      : super(_nsId, 'runScripts', ['both', 'client', 'none', 'server']);

  @override
  RunScripts $createInstance() => RunScripts(XFAAttributes());
}

class Script extends XFAObject {
  Script(XFAAttributes attributes) : super(_nsId, 'script', hasChildren: true) {
    this['currentPage'] = null;
    this['exclude'] = null;
    this['runScripts'] = null;
  }

  CurrentPage? get currentPage => prop('currentPage');
  Exclude? get exclude => prop('exclude');
  RunScripts? get runScripts => prop('runScripts');

  @override
  Script $createInstance() => Script(XFAAttributes());
}

class ScriptModel extends OptionObject {
  ScriptModel(XFAAttributes attributes)
      : super(_nsId, 'scriptModel', ['XFA', 'none']);

  @override
  ScriptModel $createInstance() => ScriptModel(XFAAttributes());
}

class Severity extends OptionObject {
  Severity(XFAAttributes attributes)
      : super(_nsId, 'severity', [
          'ignore',
          'error',
          'information',
          'trace',
          'warning',
        ]);

  @override
  Severity $createInstance() => Severity(XFAAttributes());
}

class SilentPrint extends XFAObject {
  SilentPrint(XFAAttributes attributes)
      : super(_nsId, 'silentPrint', hasChildren: true) {
    this['addSilentPrint'] = null;
    this['printerName'] = null;
  }

  AddSilentPrint? get addSilentPrint => prop('addSilentPrint');
  PrinterName? get printerName => prop('printerName');

  @override
  SilentPrint $createInstance() => SilentPrint(XFAAttributes());
}

class Staple extends XFAObject {
  Staple(XFAAttributes attributes) : super(_nsId, 'staple') {
    this['mode'] = getStringOption(attributes['mode'], [
      'usePrinterSetting',
      'on',
      'off',
    ]);
  }

  String get mode => prop('mode');

  @override
  Staple $createInstance() => Staple(XFAAttributes());
}

class StartNode extends StringObject {
  StartNode(XFAAttributes attributes) : super(_nsId, 'startNode');

  @override
  StartNode $createInstance() => StartNode(XFAAttributes());
}

class StartPage extends IntegerObject {
  StartPage(XFAAttributes attributes)
      : super(_nsId, 'startPage', 0, (n) => true);

  @override
  StartPage $createInstance() => StartPage(XFAAttributes());
}

class SubmitFormat extends OptionObject {
  SubmitFormat(XFAAttributes attributes)
      : super(_nsId, 'submitFormat', [
          'html',
          'delegate',
          'fdf',
          'xml',
          'pdf',
        ]);

  @override
  SubmitFormat $createInstance() => SubmitFormat(XFAAttributes());
}

class SubmitUrl extends StringObject {
  SubmitUrl(XFAAttributes attributes) : super(_nsId, 'submitUrl');

  @override
  SubmitUrl $createInstance() => SubmitUrl(XFAAttributes());
}

class SubsetBelow extends IntegerObject {
  SubsetBelow(XFAAttributes attributes)
      : super(_nsId, 'subsetBelow', 100, (n) => n >= 0 && n <= 100);

  @override
  SubsetBelow $createInstance() => SubsetBelow(XFAAttributes());
}

class SuppressBanner extends Option01 {
  SuppressBanner(XFAAttributes attributes) : super(_nsId, 'suppressBanner');

  @override
  SuppressBanner $createInstance() => SuppressBanner(XFAAttributes());
}

class Tagged extends Option01 {
  Tagged(XFAAttributes attributes) : super(_nsId, 'tagged');

  @override
  Tagged $createInstance() => Tagged(XFAAttributes());
}

class Template extends XFAObject {
  Template(XFAAttributes attributes)
      : super(_nsId, 'template', hasChildren: true) {
    this['base'] = null;
    this['relevant'] = null;
    this['startPage'] = null;
    this['uri'] = null;
    this['xsl'] = null;
  }

  Base? get base => prop('base');
  Relevant? get relevant => prop('relevant');
  StartPage? get startPage => prop('startPage');
  Uri? get uri => prop('uri');
  Xsl? get xsl => prop('xsl');

  @override
  Template $createInstance() => Template(XFAAttributes());
}

class Threshold extends OptionObject {
  Threshold(XFAAttributes attributes)
      : super(_nsId, 'threshold', [
          'trace',
          'error',
          'information',
          'warning',
        ]);

  @override
  Threshold $createInstance() => Threshold(XFAAttributes());
}

class To extends OptionObject {
  To(XFAAttributes attributes)
      : super(_nsId, 'to', [
          'null',
          'memory',
          'stderr',
          'stdout',
          'system',
          'uri',
        ]);

  @override
  To $createInstance() => To(XFAAttributes());
}

class TemplateCache extends XFAObject {
  TemplateCache(XFAAttributes attributes) : super(_nsId, 'templateCache') {
    this['maxEntries'] = getInteger(
        data: attributes['maxEntries'],
        defaultValue: 5,
        validate: (n) => n >= 0);
  }

  int get maxEntries => prop('maxEntries');

  @override
  TemplateCache $createInstance() => TemplateCache(XFAAttributes());
}

class Trace extends XFAObject {
  Trace(XFAAttributes attributes) : super(_nsId, 'trace', hasChildren: true) {
    this['area'] = XFAObjectArray<Area>();
  }

  XFAObjectArray<Area> get area => prop('area');

  @override
  Trace $createInstance() => Trace(XFAAttributes());
}

class Transform extends XFAObject {
  Transform(XFAAttributes attributes)
      : super(_nsId, 'transform', hasChildren: true) {
    this['groupParent'] = null;
    this['ifEmpty'] = null;
    this['nameAttr'] = null;
    this['picture'] = null;
    this['presence'] = null;
    this['rename'] = null;
    this['whitespace'] = null;
  }

  GroupParent? get groupParent => prop('groupParent');
  IfEmpty? get ifEmpty => prop('ifEmpty');
  NameAttr? get nameAttr => prop('nameAttr');
  Picture? get picture => prop('picture');
  Presence? get presence => prop('presence');
  Rename? get rename => prop('rename');
  Whitespace? get whitespace => prop('whitespace');

  @override
  Transform $createInstance() => Transform(XFAAttributes());
}

class Type extends OptionObject {
  Type(XFAAttributes attributes)
      : super(_nsId, 'type', [
          'none',
          'ascii85',
          'asciiHex',
          'ccittfax',
          'flate',
          'lzw',
          'runLength',
          'native',
          'xdp',
          'mergedXDP',
        ]);

  @override
  Type $createInstance() => Type(XFAAttributes());
}

class Uri extends StringObject {
  Uri(XFAAttributes attributes) : super(_nsId, 'uri');

  @override
  Uri $createInstance() => Uri(XFAAttributes());
}

class Validate extends OptionObject {
  Validate(XFAAttributes attributes)
      : super(_nsId, 'validate', [
          'preSubmit',
          'prePrint',
          'preExecute',
          'preSave',
        ]);

  @override
  Validate $createInstance() => Validate(XFAAttributes());
}

class ValidateApprovalSignatures extends ContentObject {
  ValidateApprovalSignatures(XFAAttributes attributes)
      : super(_nsId, 'validateApprovalSignatures');

  @override
  ValidateApprovalSignatures $createInstance() =>
      ValidateApprovalSignatures(XFAAttributes());

  @override
  void $finalize() {
    $content = ($content as String)
        .trim()
        .split(RegExp(r'\s+'))
        .where((x) => ['docReady', 'postSign'].contains(x))
        .toList();
  }
}

class ValidationMessaging extends OptionObject {
  ValidationMessaging(XFAAttributes attributes)
      : super(_nsId, 'validationMessaging', [
          'allMessagesIndividually',
          'allMessagesTogether',
          'firstMessageOnly',
          'noMessages',
        ]);

  @override
  ValidationMessaging $createInstance() => ValidationMessaging(XFAAttributes());
}

class Version extends OptionObject {
  Version(XFAAttributes attributes)
      : super(_nsId, 'version', ['1.7', '1.6', '1.5', '1.4', '1.3', '1.2']);

  @override
  Version $createInstance() => Version(XFAAttributes());
}

class VersionControl extends XFAObject {
  VersionControl(XFAAttributes attributes) : super(_nsId, 'VersionControl') {
    this['outputBelow'] = getStringOption(attributes['outputBelow'], [
      'warn',
      'error',
      'update',
    ]);
    this['sourceAbove'] = getStringOption(attributes['sourceAbove'], [
      'warn',
      'error',
    ]);
    this['sourceBelow'] = getStringOption(attributes['sourceBelow'], [
      'update',
      'maintain',
    ]);
  }

  String get outputBelow => prop('outputBelow');
  String get sourceAbove => prop('sourceAbove');
  String get sourceBelow => prop('sourceBelow');

  @override
  VersionControl $createInstance() => VersionControl(XFAAttributes());
}

class ViewerPreferences extends XFAObject {
  ViewerPreferences(XFAAttributes attributes)
      : super(_nsId, 'viewerPreferences', hasChildren: true) {
    this['ADBE_JSConsole'] = null;
    this['ADBE_JSDebugger'] = null;
    this['addViewerPreferences'] = null;
    this['duplexOption'] = null;
    this['enforce'] = null;
    this['numberOfCopies'] = null;
    this['pageRange'] = null;
    this['pickTrayByPDFSize'] = null;
    this['printScaling'] = null;
  }

  ADBE_JSConsole? get ADBE_JSConsole_ => prop('ADBE_JSConsole');
  ADBE_JSDebugger? get ADBE_JSDebugger_ => prop('ADBE_JSDebugger');
  AddViewerPreferences? get addViewerPreferences =>
      prop('addViewerPreferences');
  DuplexOption? get duplexOption => prop('duplexOption');
  Enforce? get enforce => prop('enforce');
  NumberOfCopies? get numberOfCopies => prop('numberOfCopies');
  PageRange? get pageRange => prop('pageRange');
  PickTrayByPDFSize? get pickTrayByPDFSize => prop('pickTrayByPDFSize');
  PrintScaling? get printScaling => prop('printScaling');

  @override
  ViewerPreferences $createInstance() => ViewerPreferences(XFAAttributes());
}

class WebClient extends XFAObject {
  WebClient(XFAAttributes attributes)
      : super(_nsId, 'webClient', hasChildren: true) {
    this['name'] = attributes['name']?.trim() ?? '';
    this['fontInfo'] = null;
    this['xdc'] = null;
  }

  String get name => prop('name');
  FontInfo? get fontInfo => prop('fontInfo');
  Xdc? get xdc => prop('xdc');

  @override
  WebClient $createInstance() => WebClient(XFAAttributes());
}

class Whitespace extends OptionObject {
  Whitespace(XFAAttributes attributes)
      : super(_nsId, 'whitespace', [
          'preserve',
          'ltrim',
          'normalize',
          'rtrim',
          'trim',
        ]);

  @override
  Whitespace $createInstance() => Whitespace(XFAAttributes());
}

class Window extends ContentObject {
  Window(XFAAttributes attributes) : super(_nsId, 'window');

  @override
  Window $createInstance() => Window(XFAAttributes());

  @override
  void $finalize() {
    final pair = ($content as String)
        .split(',')
        .take(2)
        .map((x) => jsParseInt(x.trim()))
        .toList();
    if (pair.any((x) => x.isNaN)) {
      $content = [0, 0];
      return;
    }
    final values = pair.map((x) => x.toInt()).toList();
    if (values.length == 1) {
      values.add(values[0]);
    }
    $content = values;
  }
}

class Xdc extends XFAObject {
  Xdc(XFAAttributes attributes) : super(_nsId, 'xdc', hasChildren: true) {
    this['uri'] = XFAObjectArray<Uri>();
    this['xsl'] = XFAObjectArray<Xsl>();
  }

  XFAObjectArray<Uri> get uri => prop('uri');
  XFAObjectArray<Xsl> get xsl => prop('xsl');

  @override
  Xdc $createInstance() => Xdc(XFAAttributes());
}

class Xdp extends XFAObject {
  Xdp(XFAAttributes attributes) : super(_nsId, 'xdp', hasChildren: true) {
    this['packets'] = null;
  }

  Packets? get packets => prop('packets');

  @override
  Xdp $createInstance() => Xdp(XFAAttributes());
}

class Xsl extends XFAObject {
  Xsl(XFAAttributes attributes) : super(_nsId, 'xsl', hasChildren: true) {
    this['debug'] = null;
    this['uri'] = null;
  }

  Debug? get debug => prop('debug');
  Uri? get uri => prop('uri');

  @override
  Xsl $createInstance() => Xsl(XFAAttributes());
}

class Zpl extends XFAObject {
  Zpl(XFAAttributes attributes) : super(_nsId, 'zpl', hasChildren: true) {
    this['name'] = attributes['name']?.trim() ?? '';
    this['batchOutput'] = null;
    this['flipLabel'] = null;
    this['fontInfo'] = null;
    this['xdc'] = null;
  }

  String get name => prop('name');
  BatchOutput? get batchOutput => prop('batchOutput');
  FlipLabel? get flipLabel => prop('flipLabel');
  FontInfo? get fontInfo => prop('fontInfo');
  Xdc? get xdc => prop('xdc');

  @override
  Zpl $createInstance() => Zpl(XFAAttributes());
}

class ConfigNamespace extends XFABuilderTableNamespace {
  const ConfigNamespace();

  static final Map<String, XFAObjectBuilder> _builders = {
    'acrobat': Acrobat.new,
    'acrobat7': Acrobat7.new,
    'ADBE_JSConsole': ADBE_JSConsole.new,
    'ADBE_JSDebugger': ADBE_JSDebugger.new,
    'addSilentPrint': AddSilentPrint.new,
    'addViewerPreferences': AddViewerPreferences.new,
    'adjustData': AdjustData.new,
    'adobeExtensionLevel': AdobeExtensionLevel.new,
    'agent': Agent.new,
    'alwaysEmbed': AlwaysEmbed.new,
    'amd': Amd.new,
    'area': Area.new,
    'attributes': Attributes.new,
    'autoSave': AutoSave.new,
    'base': Base.new,
    'batchOutput': BatchOutput.new,
    'behaviorOverride': BehaviorOverride.new,
    'cache': Cache.new,
    'change': Change.new,
    'common': Common.new,
    'compress': Compress.new,
    'compressLogicalStructure': CompressLogicalStructure.new,
    'compressObjectStream': CompressObjectStream.new,
    'compression': Compression.new,
    'config': Config.new,
    'conformance': Conformance.new,
    'contentCopy': ContentCopy.new,
    'copies': Copies.new,
    'creator': Creator.new,
    'currentPage': CurrentPage.new,
    'data': Data.new,
    'debug': Debug.new,
    'defaultTypeface': DefaultTypeface.new,
    'destination': Destination.new,
    'documentAssembly': DocumentAssembly.new,
    'driver': Driver.new,
    'duplexOption': DuplexOption.new,
    'dynamicRender': DynamicRender.new,
    'embed': Embed.new,
    'encrypt': Encrypt.new,
    'encryption': Encryption.new,
    'encryptionLevel': EncryptionLevel.new,
    'enforce': Enforce.new,
    'equate': Equate.new,
    'equateRange': EquateRange.new,
    'exclude': Exclude.new,
    'excludeNS': ExcludeNS.new,
    'flipLabel': FlipLabel.new,
    'fontInfo': FontInfo.new,
    'formFieldFilling': FormFieldFilling.new,
    'groupParent': GroupParent.new,
    'ifEmpty': IfEmpty.new,
    'includeXDPContent': IncludeXDPContent.new,
    'incrementalLoad': IncrementalLoad.new,
    'incrementalMerge': IncrementalMerge.new,
    'interactive': Interactive.new,
    'jog': Jog.new,
    'labelPrinter': LabelPrinter.new,
    'layout': Layout.new,
    'level': Level.new,
    'linearized': Linearized.new,
    'locale': Locale.new,
    'localeSet': LocaleSet.new,
    'log': Log.new,
    'map': MapElement.new,
    'mediumInfo': MediumInfo.new,
    'message': Message.new,
    'messaging': Messaging.new,
    'mode': Mode.new,
    'modifyAnnots': ModifyAnnots.new,
    'msgId': MsgId.new,
    'nameAttr': NameAttr.new,
    'neverEmbed': NeverEmbed.new,
    'numberOfCopies': NumberOfCopies.new,
    'openAction': OpenAction.new,
    'output': Output.new,
    'outputBin': OutputBin.new,
    'outputXSL': OutputXSL.new,
    'overprint': Overprint.new,
    'packets': Packets.new,
    'pageOffset': PageOffset.new,
    'pageRange': PageRange.new,
    'pagination': Pagination.new,
    'paginationOverride': PaginationOverride.new,
    'part': Part.new,
    'pcl': Pcl.new,
    'pdf': Pdf.new,
    'pdfa': Pdfa.new,
    'permissions': Permissions.new,
    'pickTrayByPDFSize': PickTrayByPDFSize.new,
    'picture': Picture.new,
    'plaintextMetadata': PlaintextMetadata.new,
    'presence': Presence.new,
    'present': Present.new,
    'print': Print.new,
    'printHighQuality': PrintHighQuality.new,
    'printScaling': PrintScaling.new,
    'printerName': PrinterName.new,
    'producer': Producer.new,
    'ps': Ps.new,
    'range': Range.new,
    'record': Record.new,
    'relevant': Relevant.new,
    'rename': Rename.new,
    'renderPolicy': RenderPolicy.new,
    'runScripts': RunScripts.new,
    'script': Script.new,
    'scriptModel': ScriptModel.new,
    'severity': Severity.new,
    'silentPrint': SilentPrint.new,
    'staple': Staple.new,
    'startNode': StartNode.new,
    'startPage': StartPage.new,
    'submitFormat': SubmitFormat.new,
    'submitUrl': SubmitUrl.new,
    'subsetBelow': SubsetBelow.new,
    'suppressBanner': SuppressBanner.new,
    'tagged': Tagged.new,
    'template': Template.new,
    'templateCache': TemplateCache.new,
    'threshold': Threshold.new,
    'to': To.new,
    'trace': Trace.new,
    'transform': Transform.new,
    'type': Type.new,
    'uri': Uri.new,
    'validate': Validate.new,
    'validateApprovalSignatures': ValidateApprovalSignatures.new,
    'validationMessaging': ValidationMessaging.new,
    'version': Version.new,
    'versionControl': VersionControl.new,
    'viewerPreferences': ViewerPreferences.new,
    'webClient': WebClient.new,
    'whitespace': Whitespace.new,
    'window': Window.new,
    'xdc': Xdc.new,
    'xdp': Xdp.new,
    'xsl': Xsl.new,
    'zpl': Zpl.new,
  };

  @override
  Map<String, XFAObjectBuilder> get builders => _builders;
}
