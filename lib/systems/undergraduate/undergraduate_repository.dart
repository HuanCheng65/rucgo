import '../../auth/session_manager.dart';
import '../../auth/topology.dart';
import '../json.dart';
import 'transcript.dart';

/// 本科教务（`jw.ruc.edu.cn`）的数据接口。凭据是 WebView 本地存储里的一段 JWT，
/// 见 [undergraduateSystem]。
class UndergraduateRepository {
  UndergraduateRepository(this._sessions);

  final SessionManager _sessions;

  static const _api = 'https://jw.ruc.edu.cn/resService/jwxtpt/v1/xsd/cjgl_xsxdsq';

  static Uri _url(String method) => Uri.parse('$_api/$method').replace(
        queryParameters: {
          'resourceCode': 'XSMH0526',
          'apiCode': 'jw.xsd.xsdInfo.controller.CjglKccjckController.$method',
        },
      );

  /// 主修方案下全部学期的成绩。
  ///
  /// 先问能不能看（没评教的看不了），再取表。请求体照抄网页：`pyfa007id` 1 是主修，
  /// `jczy013id` 空数组是全部学期；`conditions` 是网页把「无筛选条件」编码出来的
  /// 那一串，原样带上。`pageSize` 也照抄，但这个接口其实不分页：实测 30 一页回了
  /// 77 行，九个学期全在里面。
  Future<UndergradTranscript> transcript() async {
    final check = asJsonObject(
        (await _sessions.post(undergraduateSystem, _url('pjxtCheck'), const {}))
            .data);
    final code = (check['data'] as Map?)?['sfckcjcode'];
    if (code != '1') {
      if (check['errorCode'] != 'success') {
        throw FormatException('评教检查返回 errorCode=${check['errorCode']}');
      }
      throw const EvaluationRequired();
    }

    // 分项成绩（平时、期中、期末）的名字，网页拿它画表头。
    final names = parseComponentNames(asJsonObject((await _sessions.post(
            undergraduateSystem,
            Uri.parse('https://jw.ruc.edu.cn/resService/jwxtpt/v1/cjgl/'
                    'cjglInfo_cjglCjkzInfo/findCjxmInfo')
                .replace(queryParameters: {
              'resourceCode': 'XSMH0526',
              'apiCode':
                  'jw.cjgl.cjglInfo.controller.CjglCjzkglController.findCjxmInfo',
            }),
            const {}))
        .data));

    final response = await _sessions.post(undergraduateSystem, _url('findKccjList'), {
      'pyfa007id': '1',
      'jczy013id': <String>[],
      'fxjczy005id': '',
      'cjckflag': 'xsdcjck',
      'page': {
        'pageIndex': 1,
        'pageSize': 30,
        'orderBy': '[{"field":"jczy013id","sortType":"asc"}]',
        'conditions': 'QZDATASOFTJddJJVIJY29uZGl0aW9uR3JvdXAlMjIlM0ElNUIlN0IlMjJsaW5rJTIy'
            'JTNBJTIyYW5kJTIyJTJDJTIyY29uZGl0aW9uJTIyJTNBJTVCJTVEJTdEyTTECTTE',
      },
    });
    return parseTranscript(asJsonObject(response.data), componentNames: names);
  }
}
