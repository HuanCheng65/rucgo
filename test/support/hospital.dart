/// 校医院网页的合成样本：结构照学校的页面，内容全是编的。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

const hospitalHome = '''
<html><body>
<select id="patientid"><option value="900001" selected>张三</option></select>
<a href="/medical.php?openid=OPENID&x=1">门诊记录</a>
</body></html>''';

const hospitalHomeEmpty = '''
<html><body><select id="patientid"></select><a href="/binding.php?openid=OPENID">添加</a></body></html>''';

const hospitalReg1 = '''
<a href="reg2.php?openid=OPENID&lbcode=124&lbname=%E5%8F%A3%E8%85%94&dr=&patientid=">口腔科(中关村校区)</a>
<a href="reg2.php?openid=OPENID&lbcode=101&lbname=%E5%86%85%E7%A7%91&dr=&patientid=">内科(中关村校区)</a>''';

String hospitalReg2(String lbcode) => switch (lbcode) {
  '124' => '''
<a href="reg3.php?openid=OPENID&deptcode=004&deptname=%E5%8F%A3%E8%85%94%E7%A7%91&patientid=">口腔科</a>
<a href="reg3.php?openid=OPENID&deptcode=1240&deptname=%E5%8F%A3%E8%85%94%E7%A7%91%E4%B8%93%E5%AE%B6(%E5%89%AF%E4%B8%BB%E4%BB%BB%E5%8C%BB%E5%B8%88)&patientid=">口腔科专家(副主任医师)</a>''',
  _ => '<a href="reg3.php?openid=OPENID&deptcode=001&deptname=%E5%86%85%E7%A7%91&patientid=">内科</a>',
};

/// 7 天，从 12 月 27 日到次年 1 月 2 日。27 日已停止但留着号源；28 日上午有 1 个、下午约满；1 月 2 日只有上午。
const hospitalReg3 = '''
<div class="mson" id="0"><a><span class="top">周日</span><div class="center">12/27</div><div class="bottom">已停止</div></a></div>
<div class="mson" id="1"><a><span class="top">周一</span><div class="center">12/28</div><div class="bottom">有排班</div></a></div>
<div class="mson" id="6"><a><span class="top">周六</span><div class="center">1/2</div><div class="bottom">有排班</div></a></div>
<div class='datediv' id='week0'><div class="tw">上午号源</div><br><div class="listdiv"><div class="info2">剩余号源：<span>8</span></div>
<div class="info3"><input type="button" value="挂号" onclick="window.location ='./reg4.php?openid=OPENID&deptcode=004&dutystr=2026-12-27+1+%E4%B8%8A%E5%8D%88';"/></div></div></div>
<div class='datediv' id='week1'><!-- 旧的 --> <div class="tw">上午号源</div><br> <div class="listdiv"><div class="info0"><div class="info2">&nbsp;&nbsp; 剩余号源：<span class='jiage'>1</span></div></div>
<div class="info3"><input class="btn02" type="button" value="挂号" onclick="window.location ='./reg4.php?openid=OPENID&deptcode=004&deptname=%E5%8F%A3%E8%85%94%E7%A7%91&doctcode=&doctname=&fee=&dutystr=2026-12-28+1+%E4%B8%8A%E5%8D%88';"/><br></div></div>
<div class="tw">下午号源</div><br><div class="listdiv"><div class="info2">剩余号源：<span>0</span></div></div></div>
<div class='datediv' id='week6'><div class="tw">上午号源</div><br><div class="listdiv"><div class="info2">剩余号源：<span>12</span></div>
<div class="info3"><input type="button" onclick="window.location ='./reg4.php?openid=OPENID&deptcode=004&dutystr=2027-01-02+1+%E4%B8%8A%E5%8D%88';"/></div></div></div>''';

String hospitalReg4({String date = '2026-12-28', String type = '1'}) => '''
<select name="jzsd"><option value="1">1-  剩余2</option><option value="08:10:00-08:20:00">08:10-08:20  剩余1</option>
<option value="08:40:00-08:50:00">08:40-08:50  剩余0</option><option value="09:20:00-09:30:00">09:20-09:30  剩余1</option></select>
<script>var openid = 'OPENID'; var deptcode = '004'; var deptname = '口腔科'; var doctcode = ''; var doctname = '';
var dutydate = '$date'; var dutytype = '$type'; var sign = '0123456789abcdef0123456789abcdef'; var ysfwf = '';</script>''';

String hospitalBookingBlock({
  String state = '预约',
  String department = '口腔科',
  String at = '2026-12-28 09:20',
  bool cancel = true,
}) => '''
<div id="block12a" class="block12a"><div>
<div class="block12d">就诊人：张三&nbsp;&nbsp;状态：$state</div><div class="block12d">门诊号码：1234567890</div>
<div class="block12d">$department&nbsp;&nbsp;-&nbsp;&nbsp;普通门诊</div><div class="block12d">建议候诊时间：$at</div>
<div class="block12d">预约序号：32614</div>${cancel ? '''<input onclick="cancel('77','88','900001');">''' : ''}<!-- onclick="cancel('1','2','3');" -->
</div></div>''';

/// 几条记录都在同一个 `.block12` 里（2026-12-25 看学校网页确认）。
String hospitalBookings(List<String> blocks) =>
    '<form><input name="startday"></form><div id="sub0" class="block12">${blocks.join()}</div>';

const hospitalMedical = '''
<form><input name="startday"></form><table><tr><td>姓名：张三</td></tr><tr><td>科室</td><td>性质</td><td>日期</td></tr>
<tr><td>皮肤科</td><td>普通</td><td>2026-12-09</td></tr><tr><td>内科</td><td>普通</td><td>2026-11-18</td></tr></table>''';

const hospitalInvoices = '''
<form><input name="startday"></form><table><tr><th>病人性质</th><th>总计金额</th><th>收费日期</th><th>详情</th></tr>
<tr><td>学生</td><td>46.20</td><td>2026-12-09</td><td><a href="invoiceinfo.php?cf=11&fp=A1&openid=OPENID">查看</a></td></tr></table>''';

const hospitalInvoice = '''
<table><tr><th>病人姓名</th><th>药品名称</th><th>药品数量</th><th>药品单价</th></tr>
<tr><td>张三</td><td>糠酸莫米松乳膏</td><td>1</td><td>18.6元</td></tr><tr><td>张三</td><td>氯雷他定片</td><td>2</td><td>13.8元</td></tr></table>''';

const hospitalCheckups = '''
<form><input name="startday"></form><h1>体检报告</h1><div id="sub0" class="block12"><div><div class="block12d">体检人员：张三</div>
<div class="block12d">检测编号：T2026</div><div class="block12d">报告日期：2026-09-08</div></div>
<div><div class="block12d">体检人员：张三</div><div class="block12d">检测编号：T2025</div>
<div class="block12d">报告日期：2025-09-09</div></div></div>''';

final hospitalCheckup = '<script>PDFJS.getDocument("data:application/pdf;base64,${base64.encode(utf8.encode('%PDF-1.4'))}")</script>';

/// 一台假的校医院服务器，记下每个请求的方法、路径与表单。
class HospitalServer implements HttpClientAdapter {
  String home = hospitalHome;

  /// 提交挂号时回什么；抛出来的当作连接断开。
  String Function() confirm = () => 'sucess';
  String cancelled = "<script>alert('取消成功！');</script>";
  List<String> bookings = [hospitalBookingBlock()];
  final requests = <({String method, String path, Map<String, String> fields})>[];

  Iterable<String> get paths => requests.map((r) => r.path);

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? body, Future<void>? cancel) async {
    final uri = options.uri;
    final sent = body == null ? '' : utf8.decode(await body.expand((b) => b).toList());
    final fields = sent.isEmpty ? uri.queryParameters : Uri.splitQueryString(sent);
    requests.add((method: options.method, path: uri.path, fields: fields));
    final page = switch (uri.path) {
      '/reg1.php' => hospitalReg1,
      '/reg2.php' => hospitalReg2(fields['lbcode']!),
      '/reg3.php' => hospitalReg3,
      '/reg4.php' => hospitalReg4(),
      '/confirm.php' => confirm(),
      '/regcancel.php' => fields['cancel'] == '1' ? cancelled : hospitalBookings(bookings),
      '/medical.php' => hospitalMedical,
      '/invoicelist.php' => hospitalInvoices,
      '/invoiceinfo.php' => hospitalInvoice,
      '/tjbg.php' => hospitalCheckups,
      '/tjbg_zx_info.php' => hospitalCheckup,
      _ => home,
    };
    return ResponseBody.fromBytes(utf8.encode(page), 200, headers: {
      Headers.contentTypeHeader: ['text/html;charset=UTF-8'],
    });
  }

  @override
  void close({bool force = false}) {}
}
