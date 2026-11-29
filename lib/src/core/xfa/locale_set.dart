// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'namespaces.dart';
import 'utils.dart';
import 'xfa_object.dart';

final int _nsId = NamespaceIds.localeSet.id;

class CalendarSymbols extends XFAObject {
  CalendarSymbols(XFAAttributes attributes)
      : super(_nsId, 'calendarSymbols', hasChildren: true) {
    this['name'] = 'gregorian';
    this['dayNames'] = XFAObjectArray<DayNames>(2);
    this['eraNames'] = null;
    this['meridiemNames'] = null;
    this['monthNames'] = XFAObjectArray<MonthNames>(2);
  }

  String get name => prop('name');
  XFAObjectArray<DayNames> get dayNames => prop('dayNames');
  EraNames? get eraNames => prop('eraNames');
  MeridiemNames? get meridiemNames => prop('meridiemNames');
  XFAObjectArray<MonthNames> get monthNames => prop('monthNames');

  @override
  CalendarSymbols $createInstance() => CalendarSymbols(XFAAttributes());
}

class CurrencySymbol extends StringObject {
  CurrencySymbol(XFAAttributes attributes) : super(_nsId, 'currencySymbol') {
    this['name'] = getStringOption(attributes['name'], [
      'symbol',
      'isoname',
      'decimal',
    ]);
  }

  String get name => prop('name');

  @override
  CurrencySymbol $createInstance() => CurrencySymbol(XFAAttributes());
}

class CurrencySymbols extends XFAObject {
  CurrencySymbols(XFAAttributes attributes)
      : super(_nsId, 'currencySymbols', hasChildren: true) {
    this['currencySymbol'] = XFAObjectArray<CurrencySymbol>(3);
  }

  XFAObjectArray<CurrencySymbol> get currencySymbol => prop('currencySymbol');

  @override
  CurrencySymbols $createInstance() => CurrencySymbols(XFAAttributes());
}

class DatePattern extends StringObject {
  DatePattern(XFAAttributes attributes) : super(_nsId, 'datePattern') {
    this['name'] = getStringOption(attributes['name'], [
      'full',
      'long',
      'med',
      'short',
    ]);
  }

  String get name => prop('name');

  @override
  DatePattern $createInstance() => DatePattern(XFAAttributes());
}

class DatePatterns extends XFAObject {
  DatePatterns(XFAAttributes attributes)
      : super(_nsId, 'datePatterns', hasChildren: true) {
    this['datePattern'] = XFAObjectArray<DatePattern>(4);
  }

  XFAObjectArray<DatePattern> get datePattern => prop('datePattern');

  @override
  DatePatterns $createInstance() => DatePatterns(XFAAttributes());
}

class DateTimeSymbols extends ContentObject {
  DateTimeSymbols(XFAAttributes attributes) : super(_nsId, 'dateTimeSymbols');

  @override
  DateTimeSymbols $createInstance() => DateTimeSymbols(XFAAttributes());

  // TODO: spec unclear about the format of the array.
}

class Day extends StringObject {
  Day(XFAAttributes attributes) : super(_nsId, 'day');

  @override
  Day $createInstance() => Day(XFAAttributes());
}

class DayNames extends XFAObject {
  DayNames(XFAAttributes attributes)
      : super(_nsId, 'dayNames', hasChildren: true) {
    this['abbr'] = getInteger(
        data: attributes['abbr'], defaultValue: 0, validate: (x) => x == 1);
    this['day'] = XFAObjectArray<Day>(7);
  }

  int get abbr => prop('abbr');
  XFAObjectArray<Day> get day => prop('day');

  @override
  DayNames $createInstance() => DayNames(XFAAttributes());
}

class Era extends StringObject {
  Era(XFAAttributes attributes) : super(_nsId, 'era');

  @override
  Era $createInstance() => Era(XFAAttributes());
}

class EraNames extends XFAObject {
  EraNames(XFAAttributes attributes)
      : super(_nsId, 'eraNames', hasChildren: true) {
    this['era'] = XFAObjectArray<Era>(2);
  }

  XFAObjectArray<Era> get era => prop('era');

  @override
  EraNames $createInstance() => EraNames(XFAAttributes());
}

class Locale extends XFAObject {
  Locale(XFAAttributes attributes) : super(_nsId, 'locale', hasChildren: true) {
    this['desc'] = attributes['desc'] ?? '';
    this['name'] = 'isoname';
    this['calendarSymbols'] = null;
    this['currencySymbols'] = null;
    this['datePatterns'] = null;
    this['dateTimeSymbols'] = null;
    this['numberPatterns'] = null;
    this['numberSymbols'] = null;
    this['timePatterns'] = null;
    this['typeFaces'] = null;
  }

  String get desc => prop('desc');
  String get name => prop('name');
  CalendarSymbols? get calendarSymbols => prop('calendarSymbols');
  CurrencySymbols? get currencySymbols => prop('currencySymbols');
  DatePatterns? get datePatterns => prop('datePatterns');
  DateTimeSymbols? get dateTimeSymbols => prop('dateTimeSymbols');
  NumberPatterns? get numberPatterns => prop('numberPatterns');
  NumberSymbols? get numberSymbols => prop('numberSymbols');
  TimePatterns? get timePatterns => prop('timePatterns');
  TypeFaces? get typeFaces => prop('typeFaces');

  @override
  Locale $createInstance() => Locale(XFAAttributes());
}

class LocaleSet extends XFAObject {
  LocaleSet(XFAAttributes attributes)
      : super(_nsId, 'localeSet', hasChildren: true) {
    this['locale'] = XFAObjectArray<Locale>();
  }

  XFAObjectArray<Locale> get locale => prop('locale');

  @override
  LocaleSet $createInstance() => LocaleSet(XFAAttributes());
}

class Meridiem extends StringObject {
  Meridiem(XFAAttributes attributes) : super(_nsId, 'meridiem');

  @override
  Meridiem $createInstance() => Meridiem(XFAAttributes());
}

class MeridiemNames extends XFAObject {
  MeridiemNames(XFAAttributes attributes)
      : super(_nsId, 'meridiemNames', hasChildren: true) {
    this['meridiem'] = XFAObjectArray<Meridiem>(2);
  }

  XFAObjectArray<Meridiem> get meridiem => prop('meridiem');

  @override
  MeridiemNames $createInstance() => MeridiemNames(XFAAttributes());
}

class Month extends StringObject {
  Month(XFAAttributes attributes) : super(_nsId, 'month');

  @override
  Month $createInstance() => Month(XFAAttributes());
}

class MonthNames extends XFAObject {
  MonthNames(XFAAttributes attributes)
      : super(_nsId, 'monthNames', hasChildren: true) {
    this['abbr'] = getInteger(
        data: attributes['abbr'], defaultValue: 0, validate: (x) => x == 1);
    this['month'] = XFAObjectArray<Month>(12);
  }

  int get abbr => prop('abbr');
  XFAObjectArray<Month> get month => prop('month');

  @override
  MonthNames $createInstance() => MonthNames(XFAAttributes());
}

class NumberPattern extends StringObject {
  NumberPattern(XFAAttributes attributes) : super(_nsId, 'numberPattern') {
    this['name'] = getStringOption(attributes['name'], [
      'full',
      'long',
      'med',
      'short',
    ]);
  }

  String get name => prop('name');

  @override
  NumberPattern $createInstance() => NumberPattern(XFAAttributes());
}

class NumberPatterns extends XFAObject {
  NumberPatterns(XFAAttributes attributes)
      : super(_nsId, 'numberPatterns', hasChildren: true) {
    this['numberPattern'] = XFAObjectArray<NumberPattern>(4);
  }

  XFAObjectArray<NumberPattern> get numberPattern => prop('numberPattern');

  @override
  NumberPatterns $createInstance() => NumberPatterns(XFAAttributes());
}

class NumberSymbol extends StringObject {
  NumberSymbol(XFAAttributes attributes) : super(_nsId, 'numberSymbol') {
    this['name'] = getStringOption(attributes['name'], [
      'decimal',
      'grouping',
      'percent',
      'minus',
      'zero',
    ]);
  }

  String get name => prop('name');

  @override
  NumberSymbol $createInstance() => NumberSymbol(XFAAttributes());
}

class NumberSymbols extends XFAObject {
  NumberSymbols(XFAAttributes attributes)
      : super(_nsId, 'numberSymbols', hasChildren: true) {
    this['numberSymbol'] = XFAObjectArray<NumberSymbol>(5);
  }

  XFAObjectArray<NumberSymbol> get numberSymbol => prop('numberSymbol');

  @override
  NumberSymbols $createInstance() => NumberSymbols(XFAAttributes());
}

class TimePattern extends StringObject {
  TimePattern(XFAAttributes attributes) : super(_nsId, 'timePattern') {
    this['name'] = getStringOption(attributes['name'], [
      'full',
      'long',
      'med',
      'short',
    ]);
  }

  String get name => prop('name');

  @override
  TimePattern $createInstance() => TimePattern(XFAAttributes());
}

class TimePatterns extends XFAObject {
  TimePatterns(XFAAttributes attributes)
      : super(_nsId, 'timePatterns', hasChildren: true) {
    this['timePattern'] = XFAObjectArray<TimePattern>(4);
  }

  XFAObjectArray<TimePattern> get timePattern => prop('timePattern');

  @override
  TimePatterns $createInstance() => TimePatterns(XFAAttributes());
}

class TypeFace extends XFAObject {
  TypeFace(XFAAttributes attributes)
      : super(_nsId, 'typeFace', hasChildren: true) {
    this['name'] = attributes['name'] ?? '';
  }

  String get name => prop('name');

  @override
  TypeFace $createInstance() => TypeFace(XFAAttributes());
}

class TypeFaces extends XFAObject {
  TypeFaces(XFAAttributes attributes)
      : super(_nsId, 'typeFaces', hasChildren: true) {
    this['typeFace'] = XFAObjectArray<TypeFace>();
  }

  XFAObjectArray<TypeFace> get typeFace => prop('typeFace');

  @override
  TypeFaces $createInstance() => TypeFaces(XFAAttributes());
}

class LocaleSetNamespace extends XFABuilderTableNamespace {
  const LocaleSetNamespace();

  static final Map<String, XFAObjectBuilder> _builders = {
    'calendarSymbols': CalendarSymbols.new,
    'currencySymbol': CurrencySymbol.new,
    'currencySymbols': CurrencySymbols.new,
    'datePattern': DatePattern.new,
    'datePatterns': DatePatterns.new,
    'dateTimeSymbols': DateTimeSymbols.new,
    'day': Day.new,
    'dayNames': DayNames.new,
    'era': Era.new,
    'eraNames': EraNames.new,
    'locale': Locale.new,
    'localeSet': LocaleSet.new,
    'meridiem': Meridiem.new,
    'meridiemNames': MeridiemNames.new,
    'month': Month.new,
    'monthNames': MonthNames.new,
    'numberPattern': NumberPattern.new,
    'numberPatterns': NumberPatterns.new,
    'numberSymbol': NumberSymbol.new,
    'numberSymbols': NumberSymbols.new,
    'timePattern': TimePattern.new,
    'timePatterns': TimePatterns.new,
    'typeFace': TypeFace.new,
    'typeFaces': TypeFaces.new,
  };

  @override
  Map<String, XFAObjectBuilder> get builders => _builders;
}
