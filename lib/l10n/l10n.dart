import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';

import 'app_localizations.dart';
import 'catalog_es.dart';
import 'catalog_fa.dart';
import 'catalog_it.dart';
import 'catalog_pt.dart';
import 'catalog_vi.dart';
import 'catalog_zh.dart';
import 'jalali.dart';

export 'app_localizations.dart';

final Map<String, String> _decimalSeparators = {};

String get decimalSeparator => _decimalSeparators.putIfAbsent(intlLocale, () {
      final sep = NumberFormat.decimalPattern(intlLocale).symbols.DECIMAL_SEP;
      return sep == '٫' ? '.' : sep;
    });

String decimalText(String s) => s.replaceFirst('.', decimalSeparator);

const Set<String> kRtlLanguages = {'ar', 'fa', 'ur'};

bool get isRtlLanguage => kRtlLanguages.contains(appLanguage);

String ltr(String s) => isRtlLanguage ? '\u2066$s\u2069' : s;

final _grouped = <String, NumberFormat>{};

String groupedInt(int n) {
  final locale = appLanguage == 'fa' || appLanguage == 'bn' ? 'en' : intlLocale;
  return (_grouped[locale] ??= NumberFormat.decimalPattern(locale)).format(n);
}

const Map<String, Map<String, String>> _catalogNames = {'es': kExerciseNameEs, 'fa': kExerciseNameFa, 'it': kExerciseNameIt, 'pt': kExerciseNamePt, 'zh': kExerciseNameZh};
const Map<String, Map<String, List<String>>> _catalogSteps = {'es': kExerciseStepsEs, 'fa': kExerciseStepsFa, 'it': kExerciseStepsIt, 'pt': kExerciseStepsPt, 'vi': kExerciseStepsVi, 'zh': kExerciseStepsZh};

String appLanguage = 'en';
AppLocalizations t = lookupAppLocalizations(const Locale('en'));

String health(String text) => !kIsWeb && Platform.isIOS ? text.replaceAll('Health Connect', 'Apple Health') : text;

String _codeOf(Locale l) => l.scriptCode == null ? l.languageCode : '${l.languageCode}_${l.scriptCode}';

List<String> get appLanguages => AppLocalizations.supportedLocales.map(_codeOf).toList();

Locale localeOf(String code) {
  final parts = code.split('_');
  return parts.length > 1
      ? Locale.fromSubtags(languageCode: parts.first, scriptCode: parts[1])
      : Locale(code);
}

String languageNameOf(String code) => lookupAppLocalizations(localeOf(code)).languageName;

String get intlLocale => appLanguage == 'zh_Hant' ? 'zh_TW' : appLanguage;

String resolveLanguage(String code) {
  if (appLanguages.contains(code)) return code;
  final parts = code.toLowerCase().split(RegExp('[-_]'));
  final base = parts.first;
  if (base == 'zh' && parts.skip(1).any(const {'hant', 'tw', 'hk', 'mo'}.contains)) return 'zh_Hant';
  return appLanguages.contains(base) ? base : 'en';
}

void setAppLanguage(String code) {
  appLanguage = resolveLanguage(code);
  t = lookupAppLocalizations(localeOf(appLanguage));
  Intl.defaultLocale = intlLocale;
}

bool _dateSymbolsReady = false;

DateFormat _dates(DateFormat Function(String locale) build) {
  if (!_dateSymbolsReady) {
    initializeDateFormatting();
    _dateSymbolsReady = true;
  }
  return build(intlLocale);
}

extension GymL10n on AppLocalizations {
  String finishHeadline({required int prs, required int streak, required bool goalHit}) {
    if (prs > 0) return finishHeadlinePr;
    if (goalHit) return finishHeadlineGoal;
    if (streak >= 3) return finishHeadlineStreak;
    return finishHeadlineDefault;
  }

  String finishBody({required int prs, required int streak, required bool goalHit}) {
    if (prs > 0) return finishBodyPr(prs);
    if (goalHit) return finishBodyGoal;
    if (streak >= 3) return finishBodyStreak(streak);
    return finishBodyDefault;
  }

  String vsLastMonth(int pct) => vsLastMonthLabel('${pct >= 0 ? '+' : ''}$pct');

  String levelStreak(int level, int streak) => levelStreakLabel(level, streakDays(streak));

  String toolName(String id) => switch (id) {
        'rm' => toolNameRm,
        'bmi' => toolNameBmi,
        'cal' => toolNameCal,
        'bf' => toolNameBf,
        'plate' => toolNamePlate,
        'rpe' => toolNameRpe,
        'dots' => toolNameDots,
        'wilks' => toolNameWilks,
        'ffmi' => toolNameFfmi,
        'protein' => toolNameProtein,
        'water' => toolNameWater,
        _ => toolNameWarmup,
      };

  String toolTitle(String id) => switch (id) {
        'rm' => toolTitleRm,
        'bmi' => toolTitleBmi,
        'cal' => toolTitleCal,
        'bf' => toolTitleBf,
        'plate' => toolTitlePlate,
        'rpe' => toolTitleRpe,
        'dots' => toolTitleDots,
        'wilks' => toolTitleWilks,
        'ffmi' => toolTitleFfmi,
        'protein' => toolTitleProtein,
        'water' => toolTitleWater,
        _ => toolTitleWarmup,
      };

  String toolResultHint(String id) => switch (id) {
        'rm' => toolHintRm,
        'cal' => toolHintCal,
        'bf' => toolHintBf,
        'plate' => toolHintPlate,
        'protein' => toolHintProtein,
        'water' => toolHintWater,
        _ => toolHintWarmup,
      };

  String templateBlurb(String id) => switch (id) {
        'fullbody' => tplFullbody,
        'ppl' => tplPpl,
        'arnold' => tplArnold,
        'upperlower' => tplUpperlower,
        'abcd' => tplAbcd,
        'abcde' => tplAbcde,
        'stronglifts' => tplStronglifts,
        'startingstrength' => tplStartingstrength,
        'rr' => tplRr,
        'calis-push' => tplCalisPush,
        'calis-pull' => tplCalisPull,
        'calis-squat' => tplCalisSquat,
        _ => tplHome,
      };

  String toolDesc(String id) => switch (id) {
        'rm' => toolDescRm,
        'bmi' => toolDescBmi,
        'cal' => toolDescCal,
        'bf' => toolDescBf,
        'plate' => toolDescPlate,
        'rpe' => toolDescRpe,
        'dots' => toolDescDots,
        'wilks' => toolDescWilks,
        'ffmi' => toolDescFfmi,
        'protein' => toolDescProtein,
        'water' => toolDescWater,
        _ => toolDescWarmup,
      };

  String dotsLevelName(int level) => switch (level) {
        0 => dotsLevel0,
        1 => dotsLevel1,
        2 => dotsLevel2,
        3 => dotsLevel3,
        _ => dotsLevel4,
      };

  String ffmiLevelName(int level) => switch (level) {
        0 => ffmiLevel0,
        1 => ffmiLevel1,
        2 => ffmiLevel2,
        3 => ffmiLevel3,
        _ => ffmiLevel4,
      };

  String bmiCategory(String key) => switch (key) {
        'Underweight' => bmiUnderweight,
        'Normal' => bmiNormal,
        'Overweight' => bmiOverweight,
        _ => bmiObese,
      };

  String activityName(String key) => switch (key) {
        'Sedentary' => actSedentary,
        'Light' => actLight,
        'Active' => actActive,
        _ => actModerate,
      };

  String muscle(String id) => switch (id) {
        'chest' => muscleChest,
        'back' => muscleBack,
        'lowerback' => muscleLowerBack,
        'shoulders' => muscleShoulders,
        'biceps' => muscleBiceps,
        'triceps' => muscleTriceps,
        'forearm' => muscleForearm,
        'trapezius' => muscleTrapezius,
        'abdomen' => muscleAbdomen,
        'obliques' => muscleObliques,
        'quads' => muscleQuads,
        'hamstrings' => muscleHamstrings,
        'glutes' => muscleGlutes,
        'calves' => muscleCalves,
        _ => id,
      };

  String poseName(String pose) => switch (pose) {
        'front' => poseFront,
        'side' => poseSide,
        _ => poseBack,
      };

  String placePresetName(String preset) => switch (preset) {
        'gym' => placeGym,
        'home' => placeHome,
        _ => placeOutdoors,
      };

  String photoInterval(int days) => days <= 0 ? photoEveryOff : photoEveryDays(days);

  String measureName(String key) => switch (key) {
        'neck' => measureNeck,
        'shoulders' => measureShoulders,
        'chest' => measureChest,
        'arm' => measureArm,
        'forearm' => measureForearm,
        'waist' => measureWaist,
        'abdomen' => measureAbdomen,
        'bp' => measureBp,
        'hips' => measureHips,
        'thigh' => measureThigh,
        'calf' => measureCalf,
        _ => measureBodyfat,
      };

  String muscleGroupName(String key) => switch (key) {
        'Chest' => mgChest,
        'Back' => mgBack,
        'Legs' => mgLegs,
        'Shoulders' => mgShoulders,
        'Arms' => mgArms,
        'Core' => mgCore,
        _ => key,
      };

  String equipment(String id) => switch (id) {
        'Barbell' => equipBarbell,
        'Dumbbell' => equipDumbbell,
        'Cable' => equipCable,
        'Machine' => equipMachine,
        'Bodyweight' => equipBodyweight,
        'Weighted' => equipWeighted,
        'Band' => equipBand,
        'Kettlebell' => equipKettlebell,
        'Rings' => equipRings,
        'Other' => equipOther,
        _ => id.isEmpty ? equipOther : id,
      };

  String exerciseKind(String id) => switch (id) {
        'calisthenics' => kindCalisthenics,
        'cardio' => kindCardio,
        'stretch' => kindStretch,
        'sport' => kindSport,
        _ => kindStrength,
      };

  String difficulty(String id) => switch (id) {
        'Beginner' => diffBeginner,
        'Advanced' => diffAdvanced,
        _ => diffIntermediate,
      };

  String weekday(int w) =>
      _capitalize(_dates(DateFormat.EEEE).format(DateTime(2024, 1, w)));

  String weekdayInline(int w) => _dates(DateFormat.EEEE).format(DateTime(2024, 1, w));

  String weekdayShort(int w) =>
      _capitalize(_dates(DateFormat.E).format(DateTime(2024, 1, w)));

  String weekdayInitial(int w) =>
      _dates((l) => DateFormat('', l)).dateSymbols.NARROWWEEKDAYS[w % 7];

  String monthInitial(int m) => usesJalali
      ? _monthLabel(m).substring(0, 1)
      : _dates((l) => DateFormat('', l)).dateSymbols.NARROWMONTHS[m - 1];

  String monthShort(int m) => usesJalali
      ? _monthLabel(m)
      : _capitalize(_dates(DateFormat.MMM).format(DateTime(2024, m)).replaceAll('.', ''));

  String monthInline(int m) =>
      usesJalali ? _monthLabel(m) : _dates(DateFormat.MMMM).format(DateTime(2024, m));

  String monthName(int m) => usesJalali
      ? _monthLabel(m)
      : _capitalize(_dates(DateFormat.MMMM).format(DateTime(2024, m)));

  String monthYear(DateTime d) {
    final j = _jalaliOf(d);
    if (j == null) return _capitalize(_dates(DateFormat.yMMMM).format(d));
    return '${j.monthName} ${_num(j.year)}';
  }

  String fullDate(DateTime d) {
    final separator = usesJalali ? '، ' : ', ';
    return '${weekday(d.weekday)}$separator${shortDateYear(d)}';
  }

  String longDate(DateTime d) {
    final separator = usesJalali ? '، ' : ', ';
    return '${weekday(d.weekday)}$separator${shortDate(d)}';
  }

  String shortDate(DateTime d) {
    final j = _jalaliOf(d);
    if (j == null) return _dates(DateFormat.MMMd).format(d);
    return '${_num(j.day)} ${j.monthName}';
  }

  String clockTime(DateTime d) => _dates(DateFormat.Hm).format(d);

  String shortDateYear(DateTime d) {
    final j = _jalaliOf(d);
    if (j == null) return _dates(DateFormat.yMMMd).format(d);
    return '${_num(j.day)} ${j.monthName} ${_num(j.year)}';
  }

  String shortMonthYear(DateTime d) {
    final j = _jalaliOf(d);
    if (j == null) return _dates(DateFormat.yMMM).format(d);
    return '${j.monthName} ${_num(j.year)}';
  }

  bool get usesJalali => appLanguage == 'fa';

  Jalali? _jalaliOf(DateTime d) {
    if (!usesJalali) return null;
    try {
      return toJalali(d);
    } catch (_) {
      return null;
    }
  }

  String _monthLabel(int m) {
    try {
      return toJalali(DateTime(2024, m, 15)).monthName;
    } catch (_) {
      return _capitalize(_dates(DateFormat.MMMM).format(DateTime(2024, m)));
    }
  }

  String _num(int n) => _persianDigits('$n');

  int yearNumber(DateTime d) => _jalaliOf(d)?.year ?? d.year;

  String yearText(DateTime d) => usesJalali ? _num(yearNumber(d)) : '${d.year}';

  String monthOfYear(DateTime d) => _jalaliOf(d)?.monthName ?? monthName(d.month);

  String catalogName(String id, String fallback) => _catalogNames[appLanguage]?[id] ?? fallback;

  List<String> catalogSteps(String id, List<String> fallback) =>
      _catalogSteps[appLanguage]?[id] ?? fallback;
}

String _capitalize(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

const String _faDigits = '۰۱۲۳۴۵۶۷۸۹';

String _persianDigits(String s) => String.fromCharCodes(s.codeUnits
    .map((c) => c >= 0x30 && c <= 0x39 ? _faDigits.codeUnitAt(c - 0x30) : c));
