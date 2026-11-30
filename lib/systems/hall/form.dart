/// 办事大厅的表单：一份控件定义（`get-formv` 的 `plugins` 与 `table`），加上服务端
/// 按环节算好的权限（`start-data`／`deal-data` 的 `auth`），排成手机上从上到下的
/// 一列。
///
/// **定义是给电脑上的 A4 表格画的。**控件放在表格的单元格里，标签多是旁边单元格
/// 里一段单独的文字（`dOneInput`，`mobileshow` 为假）。网页的手机端不画表格：
/// 按布局顺序逐格取出 `mobileshow` 为真的控件，以控件自己的 `description` 作
/// 标题，竖着排。这里照它的做法。
///
/// **认不全就整张不认。**解析结果要么是一张完整的表单，要么是
/// [HallFormUnsupported] 加上原因（哪种控件、哪种权限值没见过），由界面改用网页。
/// 不能跳过不认识的控件照样画：少一栏的表单看上去完整，用户却以为看到了全部。
library;

import 'dart:convert';

import 'guide.dart';

/// 一栏在当前环节里怎么对待。来自服务端的权限值，含义抄自网页的
/// `getStatusByType`：
///
/// | 权限值 | 显示 | 只读 | 必填 |
/// |---|---|---|---|
/// | forbidden、hidden | 否 | — | — |
/// | front_readonly、readable | 是 | 是 | 否 |
/// | writable | 是 | 否 | 否 |
/// | require | 是 | 否 | 是 |
enum FieldAccess { hidden, readonly, editable, required }

FieldAccess? _accessOf(String auth) => switch (auth) {
      'forbidden' || 'hidden' => FieldAccess.hidden,
      'front_readonly' || 'readable' => FieldAccess.readonly,
      'writable' => FieldAccess.editable,
      'require' => FieldAccess.required,
      _ => null,
    };

/// 表单从上到下的一块。
sealed class FormBlock {
  const FormBlock();
}

/// 一段说明：表格里给手机看的文字（`dOneInput`），或一段多行富文本
/// （`dmultiText`，HTML，与办事指南同一种写法）。
class FormNote extends FormBlock {
  const FormNote(this.blocks, {this.key});

  FormNote.plain(String text, {this.key}) : blocks = [GuideParagraph([GuideRun(text)])];

  final List<GuideBlock> blocks;

  /// 来自哪个控件；显隐规则会按它把说明藏起来。
  final String? key;

  String get text => [for (final b in blocks) if (b is GuideParagraph) b.text].join('\n');
}

/// 单选、下拉、复选的一个选项。`value` 是规则与提交用的，`name` 给人看。
class FieldOption {
  const FieldOption(this.name, this.value);

  final String name;
  final String value;
}

/// 一栏。
class HallFormField extends FormBlock {
  const HallFormField({
    required this.key,
    required this.kind,
    required this.label,
    required this.access,
    this.options = const [],
    this.dateOnly = false,
    this.multiple = false,
    this.initial,
    this.placeholder,
    this.listValued = false,
    this.minWords,
    this.maxWords,
    this.maxPicks,
    this.files,
    this.defaultNow = false,
    this.defaultOption,
    this.userType,
    this.person,
    this.date,
    this.phone = false,
    this.region,
    this.country,
  });

  /// 地区栏的设置；不是地区栏为 null。
  final RegionPick? region;

  /// 国家栏的设置；不是国家栏为 null。
  final CountryPick? country;

  /// 单行输入的「手机号」类型（`value` 为 2）。网页上与文字一样，没有格式校验，
  /// 只读时点一下拨号；这里填写时给电话键盘。
  final bool phone;

  /// 时间栏怎么选；不是时间栏为 null。
  final DatePick? date;

  /// 人员搜索栏的设置；不是人员搜索栏为 null。
  final PersonSearch? person;

  /// 用户信息栏取的是哪一项，如 `mobile`、`email`（`userType`）。
  final String? userType;

  /// 换掉引擎在填写时改过的几样：只读（手写函数会把某栏锁住）、选项（数据源、
  /// 拼音会换选项）、提示文字（手写函数会改）。
  HallFormField copyWith({FieldAccess? access, List<FieldOption>? options, String? placeholder, String? label}) =>
      HallFormField(
        key: key,
        kind: kind,
        label: label ?? this.label,
        access: access ?? this.access,
        options: options ?? this.options,
        dateOnly: dateOnly,
        multiple: multiple,
        initial: initial,
        placeholder: placeholder ?? this.placeholder,
        listValued: listValued,
        minWords: minWords,
        maxWords: maxWords,
        maxPicks: maxPicks,
        files: files,
        defaultNow: defaultNow,
        defaultOption: defaultOption,
        userType: userType,
        person: person,
        date: date,
        phone: phone,
        region: region,
        country: country,
      );

  /// 时间栏默认填当前时间（`defaulttime` 为 `thistime`）。
  final bool defaultNow;

  /// 单选的默认项（选项的 `default` 为 1）。
  final FieldOption? defaultOption;

  /// 附件的限制；不是附件栏为 null。
  final FileLimits? files;

  /// 值是数组（下拉 V2、复选）而不是单个对象（单选、下拉）。
  final bool listValued;

  /// 字数下限、上限（`minWord`／`maxWord`，单行输入另有 `wordlimit`）。
  final int? minWords;
  final int? maxWords;

  /// 多选最多选几项（下拉 V2 的 `multipleLimit`）。
  final int? maxPicks;

  /// 控件键，如 `Input_51`；填写值按它存取。
  final String key;
  final FieldKind kind;

  /// 标题；网页手机端设了不显示标题（`mobileTitleHide`）的为 null。
  final String? label;

  final FieldAccess access;

  /// 单选、下拉、复选的选项。
  final List<FieldOption> options;

  /// 时间控件只到日期。
  final bool dateOnly;

  /// 下拉可以多选。
  final bool multiple;

  /// 初始值（`initdata`）：规则隐藏并要求清空时回到它。
  final Object? initial;

  /// 输入框里的提示。
  final String? placeholder;
}

/// 可以增减行的一组栏（重复表），如「其他申请人」。
class FormRepeat extends FormBlock {
  const FormRepeat({
    required this.key,
    required this.label,
    required this.access,
    required this.columns,
    this.numberColumn,
    this.maxRows,
    this.minRows,
    this.startWithOne = false,
    this.canAdd = true,
    this.canDelete = true,
    this.blankRow = const {},
  });

  final String key;
  final String? label;
  final FieldAccess access;

  /// 每一行有哪些栏，按表头的顺序。
  final List<HallFormField> columns;

  /// 自动填行号的那一列（设置 `showIndex` 与 `indexAssembly`）：网页每次增删行后
  /// 把它写成第几行（数字，从 1 起），见网页 `shouInsexList`。
  final String? numberColumn;

  /// 最多几行（`maxline`）；不限为 null。
  final int? maxRows;

  /// 至少几行（`minline`）：打开时补到这么多行，删到这么多就不能再删（网页
  /// `initMinLine`，删除时提示「不可少于 N 行」）。不限为 null。
  final int? minRows;

  /// 打开时就有一空行，删到没有也补回一行（`initAddOne`）。
  final bool startWithOne;

  /// 能加行、能删行（设置里的「添加」「删除」按钮）。
  final bool canAdd;
  final bool canDelete;

  /// 新加的一行：各格是重复节里那个控件的初值。
  final Map<String, Object?> blankRow;
}

/// 本客户端认得的栏，以及各自的填写值形状。
///
/// 形状的出处：文字、单选、时间、图片、重复表取自真实的已提交表单；下拉、复选
/// 取自网页 `getResult` 对它们的换算（下拉 `{name, value}`，下拉 V2 与复选是选项
/// 对象的数组）。
enum FieldKind {
  /// 单行输入（`dInput`）：字符串。
  text,

  /// 多行输入（`dmultiInputs`）：字符串。
  multiline,

  /// 小数（`dNumericInput`）：字符串。
  number,

  /// 用户信息（`dUser`），由系统按发起人、审批人填好：字符串。
  user,

  /// 流水号（`dSerial`）：服务端取发起数据时按当天的下一个号预填，如
  /// `20261129001`，不预占；提交时号已被别人用了会被拒，见 [HallFieldErrors.serialUsed]。
  /// 字符串。
  serial,

  /// 单选（`dRadio`）：`{name, value}`，没选是空对象或 null。
  radio,

  /// 下拉（`dSelect` 单选，`dSelectV2` 可多选）：见上。
  select,

  /// 复选（`dCheckbox`）：选项对象的数组。
  checkbox,

  /// 时间（`dCalendar`）：ISO 8601 字符串。
  date,

  /// 上传图片（`dXImage`）：图片下载地址（`auth-download?file_id=`）的数组，照网页
  /// `dXImage.uploadImage`。
  images,

  /// 人员搜索（`dUserSearch`）：`{uid, name, read_show_name}`，没选时都是空串。
  person,

  /// 附件（`dFile`）：`[{name, url, id}]`，与网页 `uploadFile` 存的一样。
  files,

  /// 选择地区（`dRegion`）：`{area, city, address, details, province}`，省市区各是
  /// `{label, value}`，`address` 是选中的各级与详细地址用 `/` 连起来。
  region,

  /// 国家／地区（`dCountryV2`）：选中国家的数组 `[{id, name}]`，单选也是数组。
  country,

  /// 引用（`dQuote`）：别的表（分步骤里前一步）某栏的值，由服务端预填，只读：字符串。
  quote,

  /// 运算（`dCount`）：按公式算出的数，如两个日期相差几天：`{value, type}`，由规则
  /// 引擎照网页算。
  count,
}

const _kinds = {
  'dInput': FieldKind.text,
  'dmultiInputs': FieldKind.multiline,
  'dNumericInput': FieldKind.number,
  'dUser': FieldKind.user,
  'dSerial': FieldKind.serial,
  'dRadio': FieldKind.radio,
  'dSelect': FieldKind.select,
  'dSelectV2': FieldKind.select,
  'dCheckbox': FieldKind.checkbox,
  'dCalendar': FieldKind.date,
  'dXImage': FieldKind.images,
  'dUserSearch': FieldKind.person,
  'dFile': FieldKind.files,
  'dRegion': FieldKind.region,
  'dCountryV2': FieldKind.country,
  'dQuote': FieldKind.quote,
  'dCount': FieldKind.count,
};

/// 不画在表单上的控件：规则（显隐、数据源、转化、验证、运算）、变量、弹窗提示、
/// 打印分页。它们改变别的栏，自己不占一栏；规则由引擎执行，见 hall_engine.dart。
const _invisible = {
  'dShowHide', 'dDataSource', 'dConversion', 'dValidate', 'dVariate', 'dAlert', 'dPageSplit',
};

/// 排版用的容器：普通表格，以及「一行一列」。
const _containers = {'dTable', 'dOneColumn'};

final _site = Uri.parse('https://service.ruc.edu.cn/');

/// 附件栏的限制，取自 `dFile` 的设置。
class FileLimits {
  const FileLimits({required this.maxCount, required this.maxMegabytes, required this.extensions});

  /// 最多几个；0 为不限（`maxNum`）。
  final int maxCount;

  /// 单个文件不超过几 MB（`MBlimit`）；0 为不限（图片栏）。
  final int maxMegabytes;

  /// 允许的扩展名（`limitALL`），小写不带点。
  final List<String> extensions;
}

/// 时间栏按什么选。
enum DateMode { date, datetime, month, year }

/// 时间栏的选法，取自 `dCalendar` 的设置，含义照网页 `disableTypeFn`、
/// `startTimeHandle`、`endTimeHandle`。
class DatePick {
  const DatePick({
    required this.mode,
    this.bindKey,
    this.isEnd = false,
    this.beforeDays,
    this.laterDays,
    this.from,
    this.to,
  });

  final DateMode mode;

  /// 起止联动的另一栏（`thistimeBind`）；不联动为 null。
  final String? bindKey;

  /// 这一栏是联动里的结束时间（`thistimeType` 为 `end`），否则是开始时间。
  final bool isEnd;

  /// 相对今天的可选范围（`disableType` 为 `relative`）：最早今天之前几天、最晚
  /// 今天之后几天；不限为 null。
  final int? beforeDays;
  final int? laterDays;

  /// 固定的可选范围（`disableType` 为 `absolute`）。
  final DateTime? from;
  final DateTime? to;
}

/// 地区栏（`dRegion`）的设置。
class RegionPick {
  const RegionPick({required this.levels, required this.requireFull, required this.hidden});

  /// 选到哪一级（`limitval`）：1 省，2 市，3 区县，4 再填详细地址。
  final int levels;

  /// 要选全（`verifyFull`）：下面还有一级就得选到那一级，到 4 还要填详细地址。
  final bool requireFull;

  /// 不列出的省份（`hideProvinces`，省份的 `value`）。
  final Set<String> hidden;
}

/// 国家栏（`dCountryV2`）的设置。
class CountryPick {
  const CountryPick({required this.multiple, required this.hidden});

  final bool multiple;

  /// 不列出的国家（`hideCountry`，国家的 `id`），如中国。
  final Set<int> hidden;
}

/// 省市区里的一项。`children` 在接口里有时是数组、有时是以序号为键的对象，
/// 这里都按原顺序摊成列表。
class RegionNode {
  const RegionNode({required this.label, required this.value, required this.children});

  final String label;
  final String value;
  final List<RegionNode> children;

  factory RegionNode.fromJson(Map<String, dynamic> json) => RegionNode(
        label: '${json['label']}'.trim(),
        value: '${json['value']}',
        children: switch (json['children']) {
          null => const [],
          final List list => [for (final c in list) RegionNode.fromJson((c as Map).cast<String, dynamic>())],
          final Map map => [for (final c in map.values) RegionNode.fromJson((c as Map).cast<String, dynamic>())],
          final other => throw FormatException('地区 ${json['label']} 的 children 是 ${other.runtimeType}'),
        },
      );
}

/// 选好的地区存成的值，照网页 `suredata`：从这一栏的初值（[initial]）出发，
/// 换上各级与详细地址，`address` 是非空的几样用 `/` 连起来。
Map<String, Object?> regionValue(
  Object? initial, {
  required RegionNode? province,
  required RegionNode? city,
  required RegionNode? area,
  required String details,
}) {
  Map<String, String> level(RegionNode? n) => {'label': n?.label ?? '', 'value': n?.value ?? ''};
  return {
    if (initial is Map) ...initial.cast<String, Object?>(),
    'province': level(province),
    'city': level(city),
    'area': level(area),
    'details': details,
    'address': [?province?.label, ?city?.label, ?area?.label, if (details.isNotEmpty) details].join('/'),
  };
}

/// 人员搜索栏（`dUserSearch`）的设置。搜谁、在哪个范围里搜由服务端按控件键定，
/// 这里只要显示与存值用到的几样。
class PersonSearch {
  const PersonSearch({required this.show, required this.readShow, required this.fields});

  /// 搜索结果每一行显示哪些字段（`selectShow`）：1 姓名、学院，2 姓名、工号，
  /// 3 姓名、工号、学院，4 姓名、学院、邮箱，5 姓名、工号、手机。
  final int show;

  /// 选中后连同姓名存下、并拼成 `read_show_name` 的字段（`readShow`）；没设为
  /// 只有姓名。
  final List<String> readShow;

  /// 按什么搜（`search_field`）：`name`、`number`，或两样都行。
  final List<String> fields;

  /// 结果一行要显示的字段名，照网页 `titleText`。
  List<String> get shownFields => switch (show) {
        1 => const ['name', 'college'],
        2 => const ['name', 'number'],
        3 => const ['name', 'number', 'college'],
        4 => const ['name', 'college', 'email'],
        5 => const ['name', 'number', 'mobile'],
        _ => throw StateError('人员搜索的显示方式 $show'),
      };
}

/// 选中搜索结果里的一行后存下的值，照网页 `liClick` 与 `getReadData`：
/// `{uid, name, college, number, …readShow 的字段, read_show_name}`。`id` 为 -1 的
/// （网页对外部人员的写法）不带 readShow 字段，显示名就是姓名。
///
/// 2026-11-29 在「校区文件传递申请」上点选核对过：存下的正是
/// `uid`（数字）、`name`、`college`、`number`、`read_show_name`（等于姓名）。
Map<String, Object?> personValue(PersonSearch search, Map<String, dynamic> row) {
  final id = row['id'];
  final value = <String, Object?>{
    'uid': id,
    'name': row['name'],
    'college': row['college'],
    'number': row['number'],
    if (id != -1)
      for (final f in search.readShow) f: row[f],
  };
  final readShow = search.readShow.isEmpty ? const ['name'] : search.readShow;
  value['read_show_name'] = id == -1
      ? row['name']
      : [for (final f in readShow) if ('${value[f] ?? ''}'.isNotEmpty) '${value[f]}'].join(' ');
  return value;
}

/// 清空人员搜索栏后的值（网页 `close` 写回 `{uid, name}`，渲染时再补上空的
/// `read_show_name`）。
const Map<String, Object?> emptyPersonValue = {'uid': '', 'name': '', 'read_show_name': ''};

/// 打开表单时弹出的须知。
class FormNotice {
  const FormNotice({required this.title, required this.content, required this.confirm, required this.countdown});

  final String title;
  final String content;

  /// 勾选框的文字，如「阅读请假须知（我已确认）」。
  final String confirm;

  /// 要读满几秒才能确认；0 为不限。
  final int countdown;
}

/// 一栏能不能在应用内填。
List<String> _fieldBlockers(HallFormField field, Map<String, dynamic> p) {
  final data = (p['attr'] as Map)['data'] as Map;
  return [
    ?switch (field.kind) {
      // 网页上可以手改运算结果（改后不再自动算），语料里的都是只读，这种还没见过。
      FieldKind.count => '可手改的运算',
      // 用定位取地址（`type` 为真）要高德或微信的定位，这里没有。
      FieldKind.region when '${data['type'] ?? 0}' != '0' => '定位取地址',
      FieldKind.country when [for (final c in (data['defaultCountry'] as List?) ?? const []) if ('$c'.isNotEmpty) c].isNotEmpty =>
        '带默认国家的国家栏',
      FieldKind.date => _dateBlocker(data),
      _ => null,
    },
    // 单行输入的类型：文字（0）、手机号（2）都按文字填；链接（6）显示成链接，还没做。
    if (p['type'] == 'dInput' && !const {'0', '2'}.contains('${data['value'] ?? '0'}')) '特殊类型的单行输入',
    if ('${data['disabledOpt'] ?? ''}'.isNotEmpty) '禁用的选项',
    if (data['linkage'] is List && (data['linkage'] as List).isNotEmpty) '选项联动',
    if ('${data['min'] ?? ''}'.isNotEmpty || '${data['max'] ?? ''}'.isNotEmpty) '复选数量限制',
  ];
}

/// 时间栏能不能填。只认语料里见过、行为已核实的几种（2026-11-29 在「学籍变动
/// 申请-休学」上点选核对）：
///
/// - 按日期、按月、按年选：值都是选中那天（那月、那年第一天）本地零点的 Date，
///   提交时序列化成 UTC 的 ISO 写法；
/// - 默认当前时间（`moment().format()`）或不带默认；
/// - 起止联动但不限天数：结束早于新的开始时，结束改成开始那天；结束只能选开始
///   当天及以后；
/// - 相对今天或固定日期的可选范围。
String? _dateBlocker(Map data) {
  if (!const {'date', 'month', 'year'}.contains(data['datetype'])) return '按日期时刻、星期等方式选的时间';
  if (!const {'notime', 'thistime'}.contains('${data['defaulttime'] ?? 'notime'}')) return '带默认值的时间';
  if (data['editappro'] == false) return '不可修改的时间';
  final range = data['datarange'];
  if (range is List && range.length == 2 && '${range[0]}'.isNotEmpty && '${range[1]}'.isNotEmpty) return '限定天数的时间';
  final bind = '${data['thistimeBind'] ?? ''}';
  if (bind.isNotEmpty) {
    if (!const {'start', 'end'}.contains(data['thistimeType'])) return '起止联动的时间';
    if ('${data['thistimeMin'] ?? ''}'.isNotEmpty || '${data['thistimeMax'] ?? ''}'.isNotEmpty) return '限定间隔天数的起止时间';
  }
  if (!const {'', 'null', 'relative', 'absolute'}.contains('${data['disableType'] ?? ''}')) return '限定可选范围的时间';
  return null;
}

DatePick _datePick(Map data) {
  int? days(Object? v) => '${v ?? ''}'.isEmpty ? null : int.parse('$v');
  DateTime? at(Object? v) => '${v ?? ''}'.isEmpty ? null : DateTime.parse('$v').toLocal();
  final bind = '${data['thistimeBind'] ?? ''}';
  return DatePick(
    // 别的选法（时刻、星期）填不了（见 [_dateBlocker]），查看时按日期时刻显示。
    mode: switch (data['datetype']) {
      'month' => DateMode.month,
      'year' => DateMode.year,
      'date' => DateMode.date,
      _ => DateMode.datetime,
    },
    bindKey: bind.isEmpty ? null : bind,
    isEnd: data['thistimeType'] == 'end',
    beforeDays: data['disableType'] == 'relative' ? days(data['beforeDays']) : null,
    laterDays: data['disableType'] == 'relative' ? days(data['laterDays']) : null,
    from: data['disableType'] == 'absolute' ? at(data['beforeTime']) : null,
    to: data['disableType'] == 'absolute' ? at(data['laterTime']) : null,
  );
}

/// 人员搜索的设置。
PersonSearch _personSearch(Map<String, dynamic> data) => PersonSearch(
      show: int.parse('${data['selectShow'] ?? '1'}'),
      readShow: [for (final f in (data['readShow'] as List?) ?? const []) '$f'],
      fields: [for (final f in (data['search_field'] as List?) ?? const []) '$f'],
    );

/// 权限值对应的状态，抄自网页 `getStatusByType`。
Map<String, Object> _statusUnder(String auth) => switch (auth) {
      'forbidden' => {'isshow': false, 'readonly': false, 'required': false, 'disappear': false, 'issave': false},
      'hidden' => {'isshow': false, 'readonly': false, 'required': false, 'disappear': true, 'issave': true},
      'front_readonly' => {'isshow': true, 'readonly': true, 'required': false, 'disappear': false, 'issave': true},
      'readable' => {'isshow': true, 'readonly': true, 'required': false, 'disappear': false, 'issave': false},
      'writable' => {'isshow': true, 'readonly': false, 'required': false, 'disappear': false, 'issave': true},
      'require' => {'isshow': true, 'readonly': false, 'required': true, 'disappear': false, 'issave': true},
      _ => throw ArgumentError.value(auth, 'auth', '没见过的权限值'),
    };

/// 解析的结果。
sealed class HallFormParse {
  const HallFormParse();
}

class HallForm extends HallFormParse {
  const HallForm({
    required this.id,
    required this.name,
    required this.blocks,
    required this.formVersionId,
    required this.plugins,
    required this.repeated,
    this.fillBlockers = const [],
    this.notices = const [],
  });

  /// 表单版本，数据源请求要带。
  final int formVersionId;

  /// 全部控件的定义，状态已按权限套好（网页 `setPluginAuth` 的结果）；[repeated]
  /// 是重复表里的列。交给引擎用，见 [engineSpec]。
  final Map<String, dynamic> plugins;
  final Map<String, dynamic> repeated;

  /// 交给引擎的这张表：控件定义加上初始值。初始值是定义里的 `data`，服务端预填了
  /// 的换成预填值——与网页 `setPluginAuth` 一样，预填值为假（空串、null）而又
  /// 不是 0 的不替换。[appId] 是事项号：表单定义里没有，数据源请求要带。
  Map<String, Object?> engineSpec(int appId, Map<String, dynamic> prefill) {
    final copy = jsonDecode(jsonEncode(plugins)) as Map<String, dynamic>;
    for (final MapEntry(:key, :value) in prefill.entries) {
      final p = copy[key];
      if (p is! Map || p['pkey'] != null && '${p['pkey']}'.isNotEmpty) continue;
      if (value == null || value == '' || value == false) continue;
      p['data'] = value;
    }
    return {
      'id': id,
      'appId': appId,
      'formVersionId': formVersionId,
      'plugins': copy,
      'rtplugins': jsonDecode(jsonEncode(repeated)),
    };
  }

  /// 能显示、但还不能在应用内填写提交的原因。空表示能填。
  final List<String> fillBlockers;

  /// 打开表单时先要读、勾选确认的须知（`dAlert`）。
  final List<FormNotice> notices;

  final int id;
  final String name;
  final List<FormBlock> blocks;
}

class HallFormUnsupported extends HallFormParse {
  const HallFormUnsupported({required this.id, required this.name, required this.reasons});

  final int id;
  final String name;

  /// 为什么认不了，如「控件 dSelectV2（下拉）」。去重，按出现先后。
  final List<String> reasons;
}

/// 把 `get-formv` 的 `d` 与服务端给这张表的权限（`auth[formId]`）解析成一列。
///
/// 权限里缺的控件，网页先找 `defaultAuth`，再没有就用定义里控件自带的 `status`；
/// 这里一样。
HallFormParse parseHallForm(Map<String, dynamic> definition, Map<String, dynamic> auth) {
  final id = definition['id'] as int;
  final name = (definition['name'] as String).trim();
  final plugins = jsonDecode(definition['plugins'] as String) as Map<String, dynamic>;
  final table = jsonDecode(definition['table'] as String) as Map<String, dynamic>;
  // 重复表里的控件在 `rtplugins`。没有重复表时它是空数组而不是空对象（PHP 把空
  // 关联数组编成了 `[]`）。
  final repeated = switch (plugins['rtplugins']) {
    final Map<String, dynamic> map => map,
    List(isEmpty: true) || null => const <String, dynamic>{},
    final other => throw FormatException('表单 $id 的 rtplugins 是 ${other.runtimeType}'),
  };
  final all = <String, Map<String, dynamic>>{
    ...(plugins['plugins'] as Map<String, dynamic>).cast(),
    ...repeated.cast(),
  };

  final reasons = <String>{};
  final blocks = <FormBlock>[];
  final placed = <String>{};

  FieldAccess access(Map<String, dynamic> p) {
    final key = p['key'] as String;
    final given = auth[key] ?? auth['defaultAuth'];
    if (given is String) {
      final value = _accessOf(given);
      if (value != null) return value;
      reasons.add('权限值 $given');
      return FieldAccess.hidden;
    }
    final status = p['status'] as Map<String, dynamic>;
    if (status['isshow'] != true) return FieldAccess.hidden;
    if (status['readonly'] == true) return FieldAccess.readonly;
    return status['required'] == true ? FieldAccess.required : FieldAccess.editable;
  }

  String? label(Map<String, dynamic> p) {
    final style = (p['attr'] as Map<String, dynamic>)['style'];
    if (style is Map && style['mobileTitleHide'] == 1) return null;
    final text = '${p['description'] ?? ''}'.trim();
    return text.isEmpty ? null : text;
  }

  HallFormField? field(Map<String, dynamic> p) {
    final type = p['type'] as String;
    final kind = _kinds[type];
    if (kind == null) {
      // 这一环节禁用（`forbidden`：不显示、不提交）的控件，网页上用户也碰不到，
      // 不认得也无妨，跳过。支付控件除外：它禁用时提交照样会转去支付。
      final given = auth[p['key']] ?? auth['defaultAuth'];
      if (given == 'forbidden' && !const {'dPaymentOrder', 'dPayment'}.contains(type)) return null;
      reasons.add('控件 $type（${p['pluginname']}）');
      return null;
    }
    final data = (p['attr'] as Map<String, dynamic>)['data'] as Map<String, dynamic>;
    final choosing = kind == FieldKind.radio || kind == FieldKind.select || kind == FieldKind.checkbox;
    // 选项从接口现取的下拉（`isRemote`），选项要等接口回来才知道。
    if (choosing && data['isRemote'] == true) {
      reasons.add('远程选项的下拉');
      return null;
    }
    final options = [
      if (choosing)
        for (final o in (data['options'] as List?) ?? const [])
          FieldOption('${(o as Map)['name']}'.trim(), '${o['value']}'.trim()),
    ];
    if (choosing && options.isEmpty) {
      reasons.add('没有选项的 $type');
      return null;
    }
    // 人员搜索只认语料里见过的：没有默认人选、没有禁选的人。这两样网页会自动选上
    // 搜到的第一个、或从结果里滤掉，还没做。
    if (kind == FieldKind.person) {
      final preset = data['default'];
      if (preset is Map && '${preset['value'] ?? ''}'.isNotEmpty) reasons.add('带默认人选的人员搜索');
      if (data['disabled'] is List && (data['disabled'] as List).isNotEmpty) reasons.add('有禁选人员的人员搜索');
    }
    final placeholder = '${data['placeholder'] ?? ''}'.trim();
    // 用户信息由系统按发起人填好；设了「允许修改」的（联系电话、邮箱这类）才能改，
    // 其余不论权限都只读，与网页一致。引用、流水号也由服务端填好，只读。
    final userLocked =
        kind == FieldKind.quote || kind == FieldKind.serial || kind == FieldKind.user && data['ischange'] != '是';
    int? count(Object? v) => switch ('${v ?? ''}'.trim()) { '' => null, final t => int.tryParse(t) };
    return HallFormField(
      listValued: type == 'dSelectV2' || type == 'dCheckbox',
      minWords: count(data['minWord']),
      maxWords: count(data['maxWord']) ?? (type == 'dInput' ? count(data['wordlimit']) : null),
      maxPicks: type == 'dSelectV2' && data['isMultiple'] == true ? count(data['multipleLimit']) : null,
      defaultNow: kind == FieldKind.date && data['defaulttime'] == 'thistime',
      defaultOption: kind == FieldKind.radio
          ? [
              for (final o in (data['options'] as List?) ?? const [])
                if ('${(o as Map)['default']}' == '1') FieldOption('${o['name']}'.trim(), '${o['value']}'.trim()),
            ].firstOrNull
          : null,
      files: kind == FieldKind.files || kind == FieldKind.images
          ? FileLimits(
              maxCount: count(data['maxNum']) ?? 0,
              // 图片栏没有大小限制的设置，由服务端判断。
              maxMegabytes: kind == FieldKind.files ? count(data['MBlimit']) ?? 10 : 0,
              extensions: [for (final e in (data['limitALL'] as List?) ?? const []) '$e'.toLowerCase()],
            )
          : null,
      key: p['key'] as String,
      kind: kind,
      label: label(p),
      access: userLocked && access(p) != FieldAccess.hidden ? FieldAccess.readonly : access(p),
      userType: kind == FieldKind.user ? '${data['userType'] ?? ''}' : null,
      person: kind == FieldKind.person ? _personSearch(data) : null,
      date: kind == FieldKind.date ? _datePick(data) : null,
      phone: type == 'dInput' && '${data['value']}' == '2',
      region: kind == FieldKind.region
          ? RegionPick(
              levels: int.parse('${data['limitval'] ?? '4'}'),
              requireFull: data['verifyFull'] == true,
              hidden: {for (final v in (data['hideProvinces'] as List?) ?? const []) '$v'},
            )
          : null,
      country: kind == FieldKind.country
          ? CountryPick(
              multiple: data['multiple'] == true,
              hidden: {for (final v in (data['hideCountry'] as List?) ?? const []) int.parse('$v')},
            )
          : null,
      options: options,
      dateOnly: kind == FieldKind.date && data['datetype'] == 'date',
      multiple: type == 'dSelectV2' && data['isMultiple'] == true,
      initial: p['initdata'],
      placeholder: placeholder.isEmpty ? null : placeholder,
    );
  }

  /// 一个控件在这一环节的状态：有权限就照 `getStatusByType` 盖在定义自带的状态
  /// 上，没有就用定义自带的。
  Map<String, dynamic> statusOf(Map<String, dynamic> p) {
    final base = Map<String, dynamic>.of((p['status'] as Map?)?.cast<String, dynamic>() ?? const {});
    final given = auth[p['key']] ?? auth['defaultAuth'];
    if (given is String) {
      if (_accessOf(given) == null) {
        reasons.add('权限值 $given');
        return base;
      }
      base.addAll(_statusUnder(given));
    }
    return base;
  }

  /// 按单元格的先后取出一张表里的控件键。合并掉的单元格没有 `dataid`。
  ///
  /// 「一行一列」不是表格，没有 `tableData`：里面的控件以 `lkey` 指向它，按
  /// `sort` 排。
  List<String> cells(Map<String, dynamic> p) {
    if (p['type'] == 'dOneColumn') {
      final inside = [
        for (final c in all.values)
          if (c['lkey'] == p['key']) c,
      ]..sort((a, b) => (a['sort'] as int).compareTo(b['sort'] as int));
      return [for (final c in inside) c['key'] as String];
    }
    final tableData = ((p['attr'] as Map<String, dynamic>)['data'] as Map<String, dynamic>)['tableData'];
    if (tableData is! Map) throw FormatException('表格 ${p['key']} 没有 tableData');
    return [
      for (final tr in tableData['trs'] as List)
        for (final td in (tr as Map)['tds'] as List)
          if ('${(td as Map)['dataid'] ?? ''}' case final String key when key.isNotEmpty) key,
    ];
  }

  void place(String key) {
    final p = all[key];
    if (p == null) throw FormatException('表单 $id 的布局里有不存在的控件 $key');
    placed.add(key);
    final type = p['type'] as String;
    // 手机上不显示的（表格里给电脑看的标签文字多是这样）跳过；规则类不论显示与否
    // 都要算进去。
    final shown = p['mobileshow'] == true;

    if (_containers.contains(type)) {
      cells(p).forEach(place);
    } else if (type == 'dRepeatTable') {
      final columns = <HallFormField>[];
      for (final cell in cells(p)) {
        placed.add(cell);
        final c = all[cell];
        if (c == null) throw FormatException('重复表 $key 里有不存在的控件 $cell');
        // 表头那一行是一格一段文字，只给电脑上看；列名取栏自己的说明。
        if (c['type'] == 'dOneInput') continue;
        final f = field(c);
        // 不显示的列与顶层不显示的栏一样不列（行里的值照旧保留、照旧提交）。
        if (f != null && f.access != FieldAccess.hidden) {
          columns.add(f.copyWith(label: f.label?.replaceAll(RegExp(r'[:：]$'), '')));
        }
      }
      final a = access(p);
      final info = (p['attr'] as Map<String, dynamic>)['setInfo'];
      final setInfo = info is Map<String, dynamic> ? info : const <String, dynamic>{};
      final buttons = setInfo['buttons'] is Map ? setInfo['buttons'] as Map : const {};
      int? rows(Object? v) => '${v ?? ''}'.isEmpty ? null : int.parse('$v');
      final trs = (((p['attr'] as Map)['data'] as Map)['tableData'] as Map)['trs'] as List;
      if (a != FieldAccess.hidden) {
        blocks.add(FormRepeat(
          key: key,
          label: label(p),
          access: a,
          columns: columns,
          numberColumn: setInfo['showIndex'] == true && '${setInfo['indexAssembly'] ?? ''}'.isNotEmpty
              ? '${setInfo['indexAssembly']}'
              : null,
          maxRows: rows(setInfo['maxline']),
          minRows: rows(setInfo['minline']),
          startWithOne: setInfo['initAddOne'] == true,
          // 没有按钮设置的老表，网页照常可增删。
          canAdd: buttons['add'] ?? true,
          canDelete: buttons['del'] ?? true,
          // 网页 `addRowPlugin`：表格第二行（数据行）逐格复制重复节里那个控件的 `data`。
          blankRow: trs.length < 2
              ? const {}
              : {
                  for (final td in (trs[1] as Map)['tds'] as List)
                    if ('${(td as Map)['dataid'] ?? ''}'.isNotEmpty)
                      '${td['dataid']}': jsonDecode(jsonEncode(all['${td['dataid']}']?['data'])),
                },
        ));
      }
    } else if (type == 'dOneInput') {
      if (!shown) return;
      final text = '${p['data'] ?? ''}'.trim();
      if (text.isNotEmpty) blocks.add(FormNote.plain(text, key: key));
    } else if (type == 'dmultiText') {
      if (!shown) return;
      try {
        final note = parseGuide('${p['data'] ?? ''}', base: _site);
        if (note.isNotEmpty) blocks.add(FormNote(note, key: key));
      } on FormatException catch (error) {
        reasons.add('多行文本：${error.message}');
      }
    } else if (type == 'dImage') {
      // 表单里的一张静态图（表头、示意图），不是上传。
      if (!shown) return;
      final src = '${p['data'] ?? ''}'.trim();
      if (src.isNotEmpty) blocks.add(FormNote([GuideImage(_site.resolve(src))], key: key));
    } else if (type == 'dLink') {
      // 固定链接，多是模板文件的下载地址。地址只剩查询串（`?file_name=…`）的是
      // 网页上也打不开的空链接，不显示。
      if (!shown) return;
      final href = '${(p['attr'] as Map)['data']['href'] ?? ''}'.trim();
      if (href.isEmpty || href.startsWith('?')) return;
      final text = label(p) ?? '${p['data'] ?? ''}'.trim();
      blocks.add(FormNote([GuideParagraph([GuideRun(text, link: _site.resolve(href))])], key: key));
    } else if (!_invisible.contains(type)) {
      if (!shown) return;
      final f = field(p);
      if (f != null && f.access != FieldAccess.hidden) blocks.add(f);
    }
  }

  for (final key in (table['layoutPluginSort'] as List).cast<String>()) {
    place(key);
  }
  // 不在布局里的控件：规则类本来就不排在表上；规则之外的就是没认出来的位置。
  for (final MapEntry(:key, value: p) in all.entries) {
    if (placed.contains(key)) continue;
    final type = p['type'] as String;
    if (!_invisible.contains(type) && type != 'dOneInput') {
      reasons.add('不在布局里的控件 $type');
    }
  }

  final notices = <FormNotice>[];
  final blockers = <String>{};
  for (final MapEntry(:key, value: p) in (plugins['plugins'] as Map<String, dynamic>).entries) {
    final type = (p as Map)['type'] as String;
    if (type != 'dAlert') continue;
    final given = auth[key] ?? auth['defaultAuth'];
    if (given is String && _accessOf(given) == FieldAccess.hidden) continue;
    final data = (p['attr'] as Map)['data'] as Map;
    // 认两种，内容都写在表单里：打开即弹、没有条件的须知（类型 1，在这里收下），
    // 与条件成立时弹出的提示（类型 4，由引擎判断，见 form_engine.js `__alert`）。
    if ('${data['defaultOrApi']}' != '2') {
      reasons.add('提示弹窗的其他用法');
      continue;
    }
    if ('${data['type']}' == '4' && const {'warning', 'error', 'alert'}.contains(data['errorType'] ?? 'warning')) continue;
    if ('${data['type']}' != '1' || '${data['condition'] ?? ''}'.trim().isNotEmpty) {
      reasons.add('提示弹窗的其他用法');
      continue;
    }
    notices.add(FormNotice(
      title: '${data['alertTitle'] ?? ''}'.trim(),
      content: '${data['alertContent'] ?? ''}'.trim(),
      confirm: '${data['affirmContent'] ?? ''}'.trim(),
      countdown: int.tryParse('${data['countDown'] ?? 0}') ?? 0,
    ));
  }

  // 交给引擎的定义：每个控件都套好这一环节的状态。
  Map<String, dynamic> withStatus(Map<String, dynamic> source) => {
        for (final MapEntry(:key, value: p) in source.entries)
          key: {...(p as Map<String, dynamic>), 'status': statusOf(p)},
      };
  final enginePlugins = withStatus((plugins['plugins'] as Map<String, dynamic>));
  final engineRepeated = withStatus(repeated);

  if (reasons.isNotEmpty) return HallFormUnsupported(id: id, name: name, reasons: reasons.toList());

  for (final block in blocks) {
    switch (block) {
      case HallFormField() when block.access != FieldAccess.readonly:
        blockers.addAll(_fieldBlockers(block, all[block.key]!));
      case FormRepeat(:final columns):
        // 只读表的行不能增删，但可写的列照样要填，与顶层的栏一样查。
        for (final column in columns) {
          if (column.access == FieldAccess.readonly) continue;
          // 重复表里的起止联动按行找另一栏，还没见过。
          if (column.date?.bindKey != null) blockers.add('重复表里的起止时间');
          if (column.kind == FieldKind.region || column.kind == FieldKind.country) blockers.add('重复表里的地区');
          blockers.addAll(_fieldBlockers(column, all[column.key]!));
        }
      default:
        break;
    }
  }

  return HallForm(
    id: id,
    name: name,
    blocks: blocks,
    formVersionId: definition['form_version_id'] as int,
    plugins: enginePlugins,
    repeated: engineRepeated,
    fillBlockers: blockers.toList(),
    notices: notices,
  );
}

/// 一栏填写值写成给人看的文字；没填为 null。
///
/// 值的形状逐种取自真实的已提交表单。对不上就报错：猜着显示，可能把「没选」写成
/// 「是」。
///
/// 图片栏写成「几张图片」，这句话要本地化，由界面给 [images]。
String? formValueText(HallFormField field, Object? raw, {String Function(int count)? images}) {
  if (raw == null) return null;
  switch (field.kind) {
    case FieldKind.text || FieldKind.multiline || FieldKind.user || FieldKind.number || FieldKind.serial || FieldKind.quote:
      // 重复表里的序号这类栏，值是数字。
      if (raw is! String && raw is! num) throw FormatException('${field.key} 的值是 ${raw.runtimeType}');
      final text = '$raw'.trim();
      return text.isEmpty ? null : text;
    case FieldKind.radio:
      if (raw is List && raw.isEmpty) return null;
      if (raw is! Map) throw FormatException('单选 ${field.key} 的值是 ${raw.runtimeType}');
      final name = '${raw['name'] ?? ''}'.trim();
      return name.isEmpty ? null : name;
    case FieldKind.select || FieldKind.checkbox:
      // 单个选项对象，或选项对象（也可能是裸的 value）的数组。
      final picked = raw is List ? raw : [raw];
      final names = [
        for (final item in picked)
          switch (item) {
            final Map m when '${m['name'] ?? ''}'.trim().isNotEmpty => '${m['name']}'.trim(),
            final Map m => _optionName(field, m['value']),
            final Object value => _optionName(field, value),
            null => throw FormatException('${field.key} 的选项是 null'),
          },
      ];
      return names.isEmpty ? null : names.join('、');
    case FieldKind.files:
      if (raw is! List) throw FormatException('附件 ${field.key} 的值是 ${raw.runtimeType}');
      final names = [for (final f in raw) '${(f as Map)['name'] ?? ''}'.trim()];
      return names.isEmpty ? null : names.join('、');
    case FieldKind.person:
      if (raw is! Map) throw FormatException('人员 ${field.key} 的值是 ${raw.runtimeType}');
      final shown = '${raw['read_show_name'] ?? ''}'.trim();
      final name = '${raw['name'] ?? ''}'.trim();
      return shown.isNotEmpty ? shown : (name.isEmpty ? null : name);
    case FieldKind.date:
      if (raw is! String) throw FormatException('时间 ${field.key} 的值是 ${raw.runtimeType}');
      if (raw.trim().isEmpty) return null;
      final at = DateTime.parse(raw.trim()).toLocal();
      String two(int n) => n.toString().padLeft(2, '0');
      final day = '${at.year}-${two(at.month)}-${two(at.day)}';
      return switch (field.date?.mode ?? (field.dateOnly ? DateMode.date : DateMode.datetime)) {
        DateMode.year => '${at.year}',
        DateMode.month => '${at.year}-${two(at.month)}',
        DateMode.date => day,
        DateMode.datetime => '$day ${two(at.hour)}:${two(at.minute)}',
      };
    case FieldKind.count:
      final value = switch (raw) {
        final Map m => m['value'],
        final String s => s,
        final num n => n,
        _ => throw FormatException('运算 ${field.key} 的值是 ${raw.runtimeType}'),
      };
      final text = '${value ?? ''}'.trim();
      return text.isEmpty ? null : text;
    case FieldKind.region:
      if (raw is! Map) throw FormatException('地区 ${field.key} 的值是 ${raw.runtimeType}');
      final address = '${raw['address'] ?? ''}'.trim();
      return address.isEmpty ? null : address;
    case FieldKind.country:
      if (raw is! List) throw FormatException('国家 ${field.key} 的值是 ${raw.runtimeType}');
      final names = [for (final c in raw) '${(c as Map)['name'] ?? ''}'.trim()];
      return names.isEmpty ? null : names.join('、');
    case FieldKind.images:
      if (raw is! List) throw FormatException('图片 ${field.key} 的值是 ${raw.runtimeType}');
      if (raw.any((i) => i is! String)) throw FormatException('图片 ${field.key} 里有不是地址的项');
      if (raw.isEmpty) return null;
      if (images == null) throw ArgumentError('图片栏 ${field.key} 要由界面给出张数的写法');
      return images(raw.length);
  }
}

String _optionName(HallFormField field, Object? value) {
  final match = field.options.where((o) => o.value == '$value').firstOrNull;
  if (match == null) throw FormatException('${field.key} 的值 $value 不在选项里');
  return match.name;
}

/// 一张已提交的表：定义解析的结果，加上填写值。
class FilledHallForm {
  const FilledHallForm({required this.form, required this.values});

  final HallFormParse form;

  /// 控件键 → 原始填写值。
  final Map<String, dynamic> values;
}
