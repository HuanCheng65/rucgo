// 办事大厅表单的规则引擎：在 QuickJS 里按网页的语义执行表单的规则。
//
// 网页的规则（显隐、动态转化、引用、数据源回填、提交前的验证）都是把控件值代进
// 一段 JavaScript 去 eval，表单作者还能写自己的函数（$selfFunction），直接读写网页
// 的 `tablevm<表单号>.plugin.plugins`、调 `$message.error`、`moment`。这里给它们
// 一套窄的替身：
//
// - 每张表一个 `tablevm<表单号>`，持有全部控件（值、状态、属性）；
// - 工具对象 `_this`：getResult／getFuncResult 与表单里实际用到的内置函数；
// - `moment`、`setTimeout`／`setInterval`（排队，一轮规则算完再执行）、
//   `sessionStorage`（内存）、`console`；
// - 一个只认 placeholder 的假 `document`。
//
// 替身之外的东西一旦被碰到（读一个不认识的全局名、调用一个不认识的工具方法），
// 记进 violations，由 Dart 那边把整个事项转网页。网页的 getResult 会吞掉求值中的
// 异常，这里照吞（结果一致），但同时记下来。
//
// 本文件不能是严格模式：要用 `with` 把规则代码里的自由变量引到替身上。
//
// 各段的语义出处见 Dart 侧 hall_engine.dart 的说明与记忆里的调研笔记。

var __E = {
  forms: {},        // 表单号 → tablevm
  order: [],        // 表单号，按加载顺序
  env: {},          // $EVN.*：url_reserve_id、url_inst_id
  messages: [],     // $message.* 的提示：{level, text}
  alerts: [],       // 条件成立时弹出的提示框（dAlert 类型 4）
  violations: [],   // 替身之外的访问
  notes: [],        // 忽略了的纯外观操作（假 document）
  timers: [],       // setTimeout / debounce 排队的函数
  intervals: {},    // setInterval：按函数源码去重，每轮都跑
  session: {},      // sessionStorage
  placeholders: {}, // 表单号 → 控件键 → 提示文字
  dsRequests: [],   // 待 Dart 去取的数据源
  current: null,    // 正在执行规则的那张表
};

function __violate(what) {
  if (__E.violations.indexOf(what) < 0) __E.violations.push(what);
}

function __note(what) {
  if (__E.notes.indexOf(what) < 0) __E.notes.push(what);
}

function __copy(v) {
  return v === undefined ? undefined : JSON.parse(JSON.stringify(v));
}

// ---------------------------------------------------------------------------
// 替身：全局名

var __allowedGlobals = {
  Object: Object, Array: Array, JSON: JSON, Math: Math, Date: Date, Number: Number,
  String: String, Boolean: Boolean, RegExp: RegExp, Error: Error, TypeError: TypeError,
  parseInt: parseInt, parseFloat: parseFloat, isNaN: isNaN, isFinite: isFinite,
  undefined: undefined, NaN: NaN, Infinity: Infinity, Set: Set, Map: Map,
  encodeURIComponent: encodeURIComponent, decodeURIComponent: decodeURIComponent,
};

var __console = { log: function () {}, error: function () {}, warn: function () {}, info: function () {} };

function __setTimeout(fn) {
  if (typeof fn === 'function') __E.timers.push(fn);
  return __E.timers.length;
}

function __setInterval(fn) {
  // 网页里这类函数每次执行都再开一个定时器、且永远停不下来（判断写在定时器外
  // 面），效果是「一直同步」。这里按函数源码只留一份，每轮规则算完都跑一次。
  if (typeof fn === 'function') __E.intervals[String(fn)] = fn;
  return 1;
}

var __sessionStorage = {
  getItem: function (k) { return Object.prototype.hasOwnProperty.call(__E.session, k) ? __E.session[k] : null; },
  setItem: function (k, v) { __E.session[k] = String(v); },
  removeItem: function (k) { delete __E.session[k]; },
};

// 假 document：只认「把某个控件的输入框提示文字改掉」。别的 DOM 操作（藏单元格、
// 改样式）是纯外观，忽略并记一笔。
function __inputStub(formId, key) {
  var stub = { style: {} };
  Object.defineProperty(stub, 'placeholder', {
    set: function (v) {
      (__E.placeholders[formId] = __E.placeholders[formId] || {})[key] = String(v);
    },
    get: function () { return ((__E.placeholders[formId] || {})[key]) || ''; },
  });
  stub.setAttribute = function () { __note('DOM 属性'); };
  return stub;
}

function __keyOfSelector(sel) {
  var m = /\[data-key=['"]?([A-Za-z]+_\d+)['"]?\]/.exec(String(sel));
  return m ? m[1] : null;
}

var __document = {
  getElementById: function (id) {
    var formId = __E.current;
    if (formId && __E.forms[formId] && __E.forms[formId].plugin.plugins[id]) return __inputStub(formId, id);
    __note('DOM getElementById ' + id);
    return null;
  },
  querySelector: function (sel) {
    var key = __keyOfSelector(sel);
    var formId = __E.current;
    if (!key || !formId) { __note('DOM querySelector ' + sel); return null; }
    return {
      style: {},
      getElementsByTagName: function () { return [__inputStub(formId, key), __inputStub(formId, key)]; },
      querySelectorAll: function () { __note('DOM 单元格 ' + key); return []; },
      querySelector: function () { __note('DOM 单元格 ' + key); return null; },
    };
  },
  querySelectorAll: function (sel) { __note('DOM querySelectorAll ' + sel); return []; },
};

var __window = new Proxy({}, {
  get: function (t, name) {
    if (typeof name !== 'string') return undefined;
    var vm = __tablevm(name);
    if (vm !== undefined) return vm;
    if (/^tablevm\d+$/.test(name)) return undefined;
    switch (name) {
      case 'sessionStorage': return __sessionStorage;
      case 'localStorage': return __sessionStorage;
      case 'document': return __document;
      case 'console': return __console;
      case 'setTimeout': return __setTimeout;
      case 'setInterval': return __setInterval;
      case 'clearInterval': case 'clearTimeout': return function () {};
    }
    if (Object.prototype.hasOwnProperty.call(__allowedGlobals, name)) return __allowedGlobals[name];
    __violate('window.' + name);
    return undefined;
  },
  set: function (t, name) { __violate('写 window.' + String(name)); return true; },
});

// tablevm 不带表单号时指正在执行规则的那张表。
function __tablevm(name) {
  if (name === 'tablevm') return __E.current ? __E.forms[__E.current] : undefined;
  var m = /^tablevm(\d+)$/.exec(name);
  if (!m) return undefined;
  if (__E.forms[m[1]]) return __E.forms[m[1]];
  // 网页只有这一环节（这一步）的表才有 tablevm；别的表的不存在。分步骤的表单里
  // 有作者抄错表号、去读另一步的表的，网页上就是读到 undefined（window.tablevmN）
  // 或抛 ReferenceError（裸名），再被 getResult 吞掉。照样处理，记下来。
  __note('不存在的表 ' + name);
  return undefined;
}

// 规则代码的作用域：`with (__sandbox) { ... }`。has 一律为真，所以规则里所有
// 自由变量都经过这里——认得的给替身，不认得的记一笔。
var __helperRef = { current: null };
var __sandbox = new Proxy({}, {
  // eval 与 __code 必须解析到真正的全局与参数上：前者才是「直接调用」，后者才拿得
  // 到要执行的代码。
  has: function (t, name) { return typeof name === 'string' && name !== '__E' && name !== 'eval' && name !== '__code'; },
  get: function (t, name) {
    if (name === Symbol.unscopables || typeof name !== 'string') return undefined;
    if (name === '_this') return __helperRef.current;
    var vm = __tablevm(name);
    if (vm !== undefined) return vm;
    if (/^tablevm\d+$/.test(name)) throw new ReferenceError(name + ' is not defined');
    switch (name) {
      case 'window': return __window;
      case 'document': return __document;
      case 'console': return __console;
      case 'sessionStorage': case 'localStorage': return __sessionStorage;
      case 'setTimeout': return __setTimeout;
      case 'setInterval': return __setInterval;
      case 'clearInterval': case 'clearTimeout': return function () {};
      case 'moment': return moment;
    }
    if (Object.prototype.hasOwnProperty.call(__allowedGlobals, name)) return __allowedGlobals[name];
    __violate('全局 ' + name);
    return undefined;
  },
  set: function (t, name, v) {
    // 给未声明的变量赋值（宽松模式下会建全局变量）：只在这次执行里有效即可。
    __violate('写全局 ' + String(name));
    return true;
  },
});

function __evalInSandbox(__code) {
  with (__sandbox) {
    return eval(__code);
  }
}

// ---------------------------------------------------------------------------
// 工具对象 _this：网页 getResult 所在模块的替身

function __capitalize(s) {
  return s ? s.charAt(0).toUpperCase() + s.slice(1) : s;
}

// 网页对 pinyin-pro 的 polyphonic 结果包了一层：前两个字的每个读法首字母大写。
function __polyphonic(text) {
  var r = pinyinPro.polyphonic(text, { toneType: 'none' }).slice();
  var cap = function (s) { return s.split(' ').map(__capitalize).join(' '); };
  if (r[0]) r[0] = cap(r[0]);
  if (r[1]) r[1] = cap(r[1]);
  return r;
}

// 网页改过的 js-pinyin：逐字先用 pinyin-pro，取不到才查它自己的字典（未随附）。
function __fullChars(text, charCase) {
  var out = '';
  for (var i = 0; i < text.length; i++) {
    var ch = text.substr(i, 1);
    var code = ch.charCodeAt(0);
    if (code > 40869 || code < 19968) { out += ch; continue; }
    var py = __capitalize(pinyinPro.pinyin(ch, { toneType: 'none' }));
    if (!py) { __violate('拼音字典 ' + ch); continue; }
    out += charCase === 1 ? py.toLowerCase() : py;
  }
  return out;
}

function __makeHelper(formId) {
  var helper = {
    formId: formId,
    keyVal: {},
    plugin: null,
    moment: moment,

    getResult: function (formulaStr, keyVal, plugin) {
      var _this = this;
      this.plugin = plugin;
      this.keyVal = Object.assign({}, keyVal || {});
      for (var key in this.keyVal) {
        var keys = key.toString().split('_');
        var value = this.keyVal[key];
        switch (keys[0]) {
          case 'Checkbox':
            this.keyVal[key] = value instanceof Array ? value.map(function (t) { return t && typeof t === 'object' ? t.value : t; }) : [];
            break;
          case 'Count': case 'Select': case 'Radio':
            this.keyVal[key] = value && typeof value === 'object' ? (value.value !== undefined ? value.value : '') : (value !== undefined && value !== null ? value : '');
            break;
          case 'CountryV2':
            this.keyVal[key] = value instanceof Array ? value.map(function (t) { return t && typeof t === 'object' ? t.name : t; }) : [];
            break;
        }
        if (key.indexOf('{') !== -1) formulaStr = formulaStr.replace(new RegExp(key, 'g'), this.keyVal[key]);
      }
      formulaStr = formulaStr.replace(/&amp;/g, '&');
      var previous = __helperRef.current;
      __helperRef.current = _this;
      try {
        return __evalInSandbox('(' + formulaStr + ')');
      } catch (e) {
        // 网页吞掉这类异常、当作 undefined；这里照做，并记下来便于排查。
        __note('求值出错：' + String(e && e.message || e));
        return undefined;
      } finally {
        __helperRef.current = previous;
      }
    },

    getFuncResult: function (formulaStr, functionStr, keyVal, plugin, formId) {
      var name = 'function' + (++__funcSeq);
      this.formId = formId;
      var previous = __helperRef.current;
      __helperRef.current = this;
      try {
        this[name] = __evalInSandbox('(' + functionStr + ')');
      } catch (e) {
        __violate('自定义函数无法解析：' + String(e && e.message || e));
        __helperRef.current = previous;
        return undefined;
      }
      __helperRef.current = previous;
      formulaStr = formulaStr.replace(/\$selfFunction/g, '_this.' + name);
      var result = this.getResult(formulaStr, keyVal, plugin);
      delete this[name];
      return result;
    },

    dateDayMinus: function (a, b, add) {
      add = add === undefined ? 0 : add;
      var n = Math.ceil((new Date(String(b)).getTime() - new Date(String(a)).getTime()) / 864e5);
      if (add) { if (isNaN(Number(add))) add = 0; n += add; }
      return n;
    },
    dateYearMinus: function (a, b) {
      return new Date(String(b)).getFullYear() - new Date(String(a)).getFullYear();
    },
    inCheckBox: function (list, v) {
      return list.map(function (t) { return String(t); }).indexOf(String(v)) !== -1 ? 1 : 2;
    },
    selectIsExistenceValue: function (list, v) {
      if (!list || !list.length || !v) return false;
      for (var i = 0; i < list.length; i++) if (list[i].value == v) return true;
      return undefined;
    },
    toPinyin: function (key, formId, mode, flag) {
      mode = mode === undefined ? 1 : mode;
      var vm = __tablevm('tablevm' + formId);
      var text = vm && vm.plugin.plugins[key] ? vm.plugin.plugins[key].data : '';
      if (!text) return '';
      if (mode == 1) {
        if (flag) {
          if (/[A-Za-z]+/.test(text)) return text;
          var chars = text.split(''), r = '';
          for (var i = 0; i < chars.length; i++) {
            if (i === 0) r += __fullChars(chars[i], 0) + ' ';
            else if (i === 1) r += __fullChars(chars[i], 0);
            else r += __fullChars(chars[i], 1);
          }
          return r;
        }
        return __fullChars(text, 0);
      }
      return __toEngDate(text, flag);
    },
    toEngListDate: function (key, formId, mode) {
      mode = mode === undefined ? 1 : mode;
      var vm = __tablevm('tablevm' + formId);
      var text = vm && vm.plugin.plugins[key] ? vm.plugin.plugins[key].data : '';
      if (!text) return '';
      if (text.indexOf('年') !== -1) text = text.replace(/[年|月|日]/g, '/').slice(0, text.length - 1);
      return __formatDate(text, mode == 1 ? 'MMMM DD YYYY' : mode == 5 ? 'yyyyMMDD' : 'MMMM YYYY');
    },
    getPinYinList: function (text, formId, key) {
      var vm = __tablevm('tablevm' + formId);
      if (!vm) throw new Error('formId不存在');
      var p = vm.plugin.plugins[key];
      if (!p) throw new Error('控件不存在');
      var poly = __polyphonic(text);
      p.data = [];
      if (poly.length === 0) { p.attr.data.options = []; return; }
      var opts = poly[0].split(' ').map(function (t) { return { value: t, name: t }; });
      for (var r = 1; r < poly.length; r++) {
        var next = [];
        var readings = poly[r].split(' ');
        opts.forEach(function (a) {
          readings.forEach(function (e) {
            var n = a.value.split(' ').length === 1 ? a.name + ' ' + e : a.name + e;
            next.push({ name: n, value: n });
          });
        });
        opts = next;
      }
      p.attr.data.options = opts;
    },
  };
  // 工具对象上不认识的方法：记一笔，返回 undefined（网页也会在调用处报错被吞）。
  return new Proxy(helper, {
    get: function (t, name) {
      if (name in t || typeof name !== 'string') return t[name];
      if (/^function\d+$/.test(name)) return undefined;
      __violate('工具方法 ' + name);
      return undefined;
    },
  });
}

var __funcSeq = 0;

function __formatDate(text, format) {
  var out = moment(text).format(format);
  return out.toLowerCase() === 'invalid date' ? text : out;
}

function __toEngDate(text, flag) {
  if (text.indexOf('年') !== -1 && flag != 5) return text.replace(/[年|月|日]/g, '-').slice(0, text.length - 1);
  if (text.indexOf('年') !== -1 && flag == 5) text = text.replace(/[年|月|日]/g, '-').slice(0, text.length - 1);
  if (flag == 1) return __formatDate(text, 'MMMM DD YYYY');
  if (flag == 5) return __formatDate(text, 'yyyyMMDD');
  return __formatDate(text, 'MMMM YYYY');
}

// ---------------------------------------------------------------------------
// tablevm：一张表

function __makeVm(spec) {
  var vm = {
    nowModeId: spec.id,
    formId: spec.id,
    appId: spec.appId,
    formVersionId: spec.formVersionId,
    plugin: { plugins: spec.plugins, rtplugins: spec.rtplugins || {} },
    helper: null,
    rules: {},     // 规则控件的运行状态，按控件键
    $message: {
      error: function (m) { __E.messages.push({ level: 'error', text: String(m) }); },
      warning: function (m) { __E.messages.push({ level: 'warning', text: String(m) }); },
      success: function () {},
      info: function () {},
    },
    $appCommonH: {
      debounce: function (name, fn) { __setTimeout(fn); },
      copyObj: __copy,
    },
    setPluginValue: function (p) {
      var list = p instanceof Array ? p : [p];
      var self = this;
      list.forEach(function (t) {
        if (!t || !t.key) return;
        if (self.plugin.plugins[t.key]) self.plugin.plugins[t.key] = t;
        else if (self.plugin.rtplugins[t.key]) self.plugin.rtplugins[t.key] = t;
      });
    },
    resetRtable: function (o) { __resetRtable(this, o); },
  };
  vm.helper = __makeHelper(spec.id);
  return vm;
}

// 重复表按行改状态：网页由重复表组件逐条执行 setRowColumn 里的操作。
function __resetRtable(vm, o) {
  if (!o || o.method !== 'setRowColumn') { __violate('resetRtable ' + (o && o.method)); return; }
  var table = vm.plugin.plugins[o.key];
  if (!table) { __violate('resetRtable 不存在的表 ' + o.key); return; }
  table.rows = table.rows || [];
  (o.data || []).forEach(function (op) {
    var rowState = (table.rows[op.row] = table.rows[op.row] || {});
    var cell = (rowState[op.column] = rowState[op.column] || {});
    if (op.type === 'setStatus') {
      if (op.status) cell.status = Object.assign(cell.status || {}, op.status);
      if (op.data !== undefined && table.data instanceof Array && table.data[op.row]) table.data[op.row][op.column] = __copy(op.data);
    } else if (op.type === 'setAttrData') {
      cell.attr = Object.assign(cell.attr || {}, op.attr || {});
    } else {
      __violate('resetRtable 操作 ' + op.type);
    }
  });
}

// ---------------------------------------------------------------------------
// 规则：每种一段，语义照网页组件

function __keyValOf(vm, data) {
  var t = {};
  for (var e in data.keyval) {
    var a = data.keyval[e];
    if (a.type === 'plugin') {
      t[e] = a.evalVar;
      t[a.key + 'Data'] = vm.plugin.plugins[a.key] ? vm.plugin.plugins[a.key].data : '';
    } else {
      t[e] = a.evalMethod;
    }
  }
  return t;
}

function __runs(p) {
  return p.status && p.status.isshow && !p.status.readonly;
}

// 显隐（dshowhide.setStatus）。每个条件记两样：上次求值读到的值（lastAllData）、
// 上次的真假（lastData）。值没变就不再看，除非条件成立而目标栏又被别处改过（那时
// 最多再套用 __maxReapply 次）；值变了、条件由假变真，套用这个条件的设置。
var __maxReapply = 3;

function __showHide(vm, p, state) {
  if (!__runs(p)) return;
  var data = p.attr.data;
  var lastData = (state.lastData = state.lastData || {});
  var lastAllData = (state.lastAllData = state.lastAllData || {});
  var reapply = (state.reapply = state.reapply || {});
  var conditions = data.conditions || {};
  var controls = data.controls || [];
  for (var e in controls) {
    var c = controls[e];
    var cond = conditions[c.conkey];
    var expr = cond ? cond.expression : '';
    if (!expr) continue;
    var kv = __keyValOf(vm, data);
    var s = JSON.stringify(kv);
    var o = !!vm.helper.getResult(expr, kv, vm.plugin);
    var same = lastAllData[e] === s;
    if (!same) delete reapply[e];
    var need = o && __needReapply(vm, p, c.setInfo, e);
    var times = reapply[e] && reapply[e].s === s ? reapply[e].times : 0;
    var again = same && times < __maxReapply && need;
    if (same && !again) continue;
    lastAllData[e] = s;
    if ((lastData[e] !== o && o) || (!same && need) || again) {
      __applySetInfo(vm, c.setInfo);
      if (need) reapply[e] = { s: s, times: again ? times + 1 : times };
    }
    lastData[e] = o;
  }
}

function __needReapply(vm, p, setInfo, e) {
  if (!setInfo || setInfo instanceof Array) return false;
  var plugins = setInfo.plugins || [];
  for (var i = 0; i < plugins.length; i++) {
    var target = vm.plugin.plugins[plugins[i]];
    if (!target || __laterActive(vm, p, plugins[i], e)) continue;
    if (setInfo.isShow != 2 && target.status.isshow !== !!setInfo.isShow) return true;
    if (setInfo.isRequired != 2 && target.status.required !== !!setInfo.isRequired) return true;
    if (setInfo.isEmpty == 1 && JSON.stringify(target.data) !== JSON.stringify(target.initdata)) return true;
  }
  return false;
}

function __laterActive(vm, p, key, e) {
  var controls = p.attr.data.controls || [];
  var conditions = p.attr.data.conditions || {};
  var after = false;
  for (var i in controls) {
    if (String(i) === String(e)) { after = true; continue; }
    if (!after) continue;
    var c = controls[i];
    var targets = c.setInfo && c.setInfo.plugins ? c.setInfo.plugins : [];
    if (targets.indexOf(key) === -1) continue;
    var expr = conditions[c.conkey] ? conditions[c.conkey].expression : '';
    if (expr && vm.helper.getResult(expr, __keyValOf(vm, p.attr.data), vm.plugin)) return true;
  }
  return false;
}

function __applySetInfo(vm, setInfo) {
  if (!setInfo || setInfo instanceof Array) return;
  (setInfo.plugins || []).forEach(function (key) {
    var t = vm.plugin.plugins[key];
    if (!t) return;
    if (setInfo.isShow != 2) t.status.isshow = !!setInfo.isShow;
    if (setInfo.isRequired != 2) { t.showHideSet = true; t.status.required = !!setInfo.isRequired; }
    var prefix = key.split('_')[0];
    if (setInfo.isEmpty == 1 && prefix !== 'MultiText' && prefix !== 'Text') t.data = __copy(t.initdata);
  });
}

// 动态转化（dConversion.countResult）：读的值变了才算；结果不是 undefined、又与
// 上次不同，才写进目标栏。
function __conversion(vm, p, state) {
  if (!__runs(p)) return;
  var data = p.attr.data;
  var kv = __keyValOf(vm, data);
  var s = JSON.stringify(kv);
  if (state.lastAllData === s) return;
  state.lastAllData = s;
  var rule = data.rule || '';
  var a = rule.indexOf('$selfFunction') !== -1 && data.functionStr
    ? vm.helper.getFuncResult(rule, data.functionStr, kv, vm.plugin, vm.formId)
    : vm.helper.getResult(rule, kv, vm.plugin);
  if (a === undefined) return;
  a = JSON.stringify(a);
  var target = vm.plugin.plugins[data.targetPlugin];
  if (state.lastData !== a && target) {
    state.lastData = a;
    target.data = JSON.parse(a);
  }
}

// 数据源（ddatasource）：type 1 加载时取一次，type 2 参数变了就重取。取数由 Dart
// 去做，这里只算出要不要取、参数是什么。
function __dataSource(vm, p, state) {
  var data = p.attr.data;
  if (data.onlyRefresh == 2) return;
  if (data.runStatus && data.runStatus.length) { __violate('数据源的运行状态限制'); return; }
  if (data.activeType == 1) return __rowDataSource(vm, p, state);
  if (state.requested !== undefined) {
    if (!p.status.isshow) return;
    if (p.status.readonly && data.targetColumn != 2) return;
  }
  var params = __dsParams(vm, data);
  if (params === null) return;
  var fire = false;
  if (data.type == 2) fire = state.requested === undefined || __paramsChanged(data, params, state.requested);
  else if (data.type == 1) fire = state.requested === undefined;
  else { __violate('数据源类型 ' + data.type); return; }
  if (!fire) return;
  state.requested = params;
  __pushRequest(vm, p, params);
}

function __dsParams(vm, data) {
  var out = {};
  var conditions = data.conditions || [];
  for (var i = 0; i < conditions.length; i++) {
    var c = conditions[i];
    if (c.type == 1) {
      out[c.key] = vm.plugin.plugins[c.value] ? vm.plugin.plugins[c.value].data : '';
    } else if (c.type === 0 || c.type == 0) {
      var env = __envValue(String(c.value));
      if (env === null) return null;
      out[c.key] = env;
    } else {
      __violate('数据源条件类型 ' + c.type);
      return null;
    }
  }
  return out;
}

// 数据源条件里的环境值，照网页 evnHelper.get：不以 $EVN 开头的原样当字面量（如
// accommodation）；$EVN.url_* 取网址里的参数。认不得的返回 null 并记违规。
//
// 发起时网址里没有申请号，网页也送空串。预约号则不同：要它的表单是预约大厅转来
// 的，没有预约号取回的是空的，表单填不成，网页上也一样。这种表单要从预约进来，
// 单独发起不了，算违规。
function __envValue(value) {
  if (value.split('.')[0] !== '$EVN') return value;
  var m = /^\$EVN\.url_(reserve_id|inst_id)$/.exec(value);
  if (!m) { __violate('数据源环境变量 ' + value); return null; }
  if (__E.env[m[1]] !== undefined) return __E.env[m[1]];
  if (m[1] === 'reserve_id') { __violate('数据源要预约号（须从预约进入）'); return null; }
  return '';
}

// 按重复表逐行取的数据源（activeType 1），照网页 getParams 与 commonDataChange：
// 条件里取列的，按 selectRetable 那个重复表的每一行取那一列（空着为 ""），并带上
// 行号 rRetableRowNum；其余条件各行共用。整体有变（type 2）或第一次（type 1）
// 时，逐行与上次比，只为变了的行发请求；行数比上次少（删了行）时一个都不发。
function __rowDataSource(vm, p, state) {
  var data = p.attr.data;
  var table = vm.plugin.plugins[data.selectRetable];
  if (!table) return;
  if (table.attr && table.attr.setInfo && +table.attr.setInfo.pageSize) { __violate('分页重复表的逐行数据源'); return; }
  if (state.requested !== undefined) {
    if (!p.status.isshow) return;
    if (p.status.readonly && data.targetColumn != 2) return;
  }
  var top = {}, columns = {};
  var conditions = data.conditions || [];
  for (var i = 0; i < conditions.length; i++) {
    var c = conditions[i];
    if (c.type == 1) {
      var column = vm.plugin.rtplugins[c.value];
      if (column && c.key) columns[c.key] = column.key;
    } else {
      var prefix = '$EVN.formData' + vm.formId + '_';
      var value = String(c.value);
      if (value.indexOf(prefix) !== -1) {
        var own = vm.plugin.plugins[value.replace(prefix, '')];
        if (!own) { __violate('数据源条件 ' + value); return; }
        top[c.key] = own.data;
      } else {
        var env = __envValue(value);
        if (env === null) return;
        top[c.key] = env;
      }
    }
  }
  var rows = (table.data || []).map(function (row, index) {
    var r = {};
    for (var k in columns) r[k] = row[columns[k]] !== undefined ? row[columns[k]] : '';
    r.rRetableRowNum = index;
    return r;
  });
  var now = Object.assign({}, top, { paramsData: rows });
  var fire;
  if (data.type == 2) fire = state.requested === undefined || JSON.stringify(now) !== JSON.stringify(state.requested);
  else if (data.type == 1) fire = state.requested === undefined;
  else { __violate('数据源类型 ' + data.type); return; }
  if (!fire) return;
  var before = state.requested || {};
  var last = before.paramsData || [];
  if (rows.length >= last.length) {
    rows.forEach(function (row, index) {
      var a = Object.assign({}, top, row);
      var b = Object.assign({}, before, last[index] || {});
      delete b.paramsData;
      if (!__rowParamsChanged(data, a, b)) return;
      __pushRequest(vm, p, Object.assign({}, top, row));
    });
  }
  state.requested = __copy(now);
}

// 网页 compareParams 对一行的比较：非触发条件的键加行号。
function __rowParamsChanged(data, now, before) {
  var a = {}, b = {};
  (data.conditions || []).forEach(function (c) {
    if (c.isTrigger) return;
    a[c.key] = now[c.key] !== undefined ? now[c.key] : null;
    b[c.key] = before[c.key] !== undefined ? before[c.key] : null;
  });
  a.rRetableRowNum = now.rRetableRowNum;
  b.rRetableRowNum = before.rRetableRowNum !== undefined ? before.rRetableRowNum : null;
  return JSON.stringify(a) !== JSON.stringify(b);
}

function __pushRequest(vm, p, params) {
  var data = p.attr.data;
  var configure = {};
  for (var s in (data.sourceConfig || {})) configure[s] = data.sourceConfig[s].value;
  __E.dsRequests.push({
    formId: vm.formId, key: p.key,
    request: {
      id: data.sourceid, configure: configure, inst_id: 0, app_id: vm.appId,
      form_version_id: vm.formVersionId, component: p.key,
      params: Object.assign({ formId: vm.formId, pluginKey: p.key }, params),
    },
  });
}

function __paramsChanged(data, now, before) {
  var a = {}, b = {};
  (data.conditions || []).forEach(function (c) {
    if (c.isTrigger) return;
    a[c.key] = now && now[c.key] !== undefined ? now[c.key] : null;
    b[c.key] = before && before[c.key] !== undefined ? before[c.key] : null;
  });
  return JSON.stringify(a) !== JSON.stringify(b);
}

// 取回来的数据填回去（ddatasource.setPluginData）。
function __applyDataSource(formId, key, response, params) {
  var vm = __E.forms[formId];
  var p = vm.plugin.plugins[key];
  var data = p.attr.data;
  if (response.e == -1) return;
  if (response.e == -2) { vm.$message.warning(response.m); return; }
  if (response.e != 0) { __violate('数据源出错 ' + key + '：' + response.m); return; }
  var list = response.d ? response.d.list : undefined;
  // 网页 setPluginData 只排除 undefined：list 为 null 时它在 setplugin 里读 null 的
  // 属性抛错，这次回填连同数据源自己的值都没写。效果照样：什么都不写。
  if (list === null && data.resultKey && data.resultKey !== 'autoplugin') {
    __note('数据源 ' + key + ' 回了空的 list');
    return;
  }
  if (list !== undefined && data.resultKey) {
    if (data.resultKey === 'setplugin') {
      for (var target in (data.mapConfig || {})) {
        var conf = data.mapConfig[target];
        var v = list[conf.key] !== undefined && list[conf.key] !== null ? list[conf.key] : '';
        __setOne(vm, data, target, v, conf.targetColumn);
        if (conf.twoKey) __setOne(vm, data, target, list[conf.twoKey] !== undefined ? list[conf.twoKey] : '', conf.twoTargetColumn);
      }
    } else if (data.resultKey === 'setrplugin' && data.activeType == 1) {
      __setRow(vm, data, list, params ? params.rRetableRowNum : undefined);
    } else if (data.resultKey === 'autoplugin' || data.resultKey === 'setrplugin') {
      __violate('数据源回填方式 ' + data.resultKey);
    } else {
      __setOne(vm, data, data.resultKey, list, undefined);
    }
  }
  p.data = response.d;
}

// 数据源把一组行填进重复表（setplugin 的目标是重复表），照网页 setPluginOneData
// 与 repeatTableChangeData：每一行先取各列的初值（getInitDataByPkey：表格第二行逐格
// 复制重复节控件的 data），再按 childrens 把结果里对应的键写进去（结果里没有的键
// 写成 undefined，存值时就没有这一列，网页一样）。结果为空串时写成没有行。
function __setRepeat(vm, data, table, value, col) {
  var conf = (data.mapConfig || {})[table.key];
  var children = conf && conf.childrens;
  if (!children) { __violate('数据源回填重复表没有列映射 ' + table.key); return; }
  if (col != 1) { __violate('数据源按 targetColumn ' + col + ' 回填重复表'); return; }
  if (table.attr.data.repeatTableType) { __violate('多行表头的重复表 ' + table.key); return; }
  if (value === '') value = [];
  if (!(value instanceof Array)) { __violate('数据源给重复表的不是数组 ' + table.key); return; }
  var trs = table.attr.data.tableData.trs;
  var rows = value.map(function (row) {
    var s = {};
    trs[1].tds.forEach(function (td) {
      if (td.dataid) s[td.dataid] = __copy(vm.plugin.rtplugins[td.dataid].data);
    });
    for (var o in s) {
      var r = children[o] ? (children[o].key ? children[o].key : children[o]) : '';
      if (r) s[o] = row[r];
    }
    return s;
  });
  table.data = __copy(rows);
}

function __setOne(vm, data, key, value, column) {
  var t = vm.plugin.plugins[key];
  if (!t) return;
  var col = column ? column : data.targetColumn;
  if (t.type === 'dRepeatTable') return __setRepeat(vm, data, t, value, col);
  if (col == 1) t.data = __copy(value);
  else if (col == 2) t.attr.data.options = __copy(value);
  else __violate('数据源回填列 ' + col);
}

// ---------------------------------------------------------------------------
// 一轮：所有表的所有规则按定义顺序各跑一次；之后跑排队的定时器。到不再变化为止。

// 运算（dCount）：照网页 countResult，只认非重复表的公式（nrtablecount）。值是
// {value, type}，type 为 1 表示用户手改过，之后不再算；参与计算的值没变不重算；
// 结果不是数不写。网页不看是否显示、是否只读。2026-11-29 在「学生因公出国
// （境）审批」上选起止日期核对：12 月 1 日到 10 日写成 {type: 0, value: 10}。
function __count(vm, p, state) {
  var d = p.attr.data;
  if (d.type !== 'nrtablecount') { __violate('运算类型 ' + d.type); return; }
  if (d.bind) { __violate('运算结果写到别的栏'); return; }
  if (typeof p.data === 'string' || typeof p.data === 'number') p.data = { value: p.data, type: 0 };
  if (!p.data || typeof p.data !== 'object') { __violate('运算的值 ' + JSON.stringify(p.data)); return; }
  if (p.data.type) return;
  var kv = {};
  for (var e in d.keyval) {
    var a = d.keyval[e];
    if (a.type === 'plugin') {
      if (!vm.plugin.plugins[a.key]) continue;
      kv[e] = a.evalVar;
      kv[a.key + 'Data'] = vm.plugin.plugins[a.key].data;
    } else {
      kv[e] = a.evalMethod;
    }
  }
  var s = JSON.stringify(kv);
  if (state.lastAll === s) return;
  state.lastAll = s;
  var result = vm.helper.getResult(String(d.rule || ''), kv, vm.plugin);
  if (isNaN(result)) return;
  // 网页 lastData 起初为空串（第一次算出数就写）。
  if (state.last === undefined) state.last = '';
  if (state.last !== result) {
    state.last = result;
    p.data = { value: result, type: p.data.type };
  }
}

// 提示弹窗（dAlert）里条件触发的那种（类型 4，内容写在表单里）：照网页 handleEdit，
// 条件从不成立变成成立时弹一次。网页只在只读时不判断，不看是否显示。打开即弹的
// 须知（类型 1）由 Dart 在打开表单时处理，这里不管。
function __alert(vm, p, state) {
  var d = p.attr.data;
  if (String(d.type) !== '4' || String(d.defaultOrApi) !== '2') return;
  if (p.status && p.status.readonly) return;
  var e = vm.helper.getResult(String(d.condition || ''), __keyValOf(vm, d), vm.plugin);
  e = !isNaN(e) && !!e;
  if (e && e !== state.last) {
    __E.alerts.push({
      formId: vm.formId, key: p.key, title: String(d.alertTitle || ''), content: String(d.alertContent || ''),
      kind: String(d.errorType || 'warning'), proceed: String(d.btn || ''), exit: String(d.closeBtn || ''),
    });
  }
  state.last = e;
}

var __ruleTypes = { dShowHide: __showHide, dConversion: __conversion, dDataSource: __dataSource, dAlert: __alert };

function __snapshot() {
  var out = {};
  __E.order.forEach(function (id) { out[id] = __E.forms[id].plugin; });
  return JSON.stringify(out) + JSON.stringify(__E.placeholders);
}

function __pass() {
  __E.order.forEach(function (id) {
    var vm = __E.forms[id];
    __E.current = id;
    var plugins = vm.plugin.plugins;
    Object.keys(plugins).forEach(function (key) {
      var p = plugins[key];
      if (!p) return;
      // 引用（dQuote）的值由服务端预填（网页比较草稿时把 Quote_ 与 User_、
      // Serial_ 一样当作服务端的栏剔除），网页端不求值，这里也不碰。
      if (p.type === 'dCount') return __count(vm, p, (vm.rules[key] = vm.rules[key] || {}));
      var run = __ruleTypes[p.type];
      if (!run) return;
      var state = (vm.rules[key] = vm.rules[key] || {});
      run(vm, p, state);
    });
  });
  __E.current = null;
  var timers = __E.timers;
  __E.timers = [];
  timers.forEach(function (fn) { try { fn(); } catch (e) { __note('定时器出错：' + String(e && e.message || e)); } });
  for (var k in __E.intervals) { try { __E.intervals[k](); } catch (e) { __note('定时器出错：' + String(e && e.message || e)); } }
}

function __settle() {
  for (var i = 0; i < 20; i++) {
    var before = __snapshot();
    __pass();
    if (__snapshot() === before && !__E.timers.length) return true;
  }
  __violate('规则 20 轮仍未稳定');
  return false;
}

// ---------------------------------------------------------------------------
// 提交前检查（formtable.getSaveFormData 的 isCheck 分支）

var __regulars = {
  1: /^(?=^.{3,255}$)[a-zA-Z0-9][-a-zA-Z0-9]{0,62}(\.[a-zA-Z0-9][-a-zA-Z0-9]{0,62})+$/,
  2: /^(?=^.{3,255}$)(http(s)?:\/\/)?(www\.)?[a-zA-Z0-9][-a-zA-Z0-9]{0,62}(\.[a-zA-Z0-9][-a-zA-Z0-9]{0,62})+(:\d+)*(\/\w+\.\w+)*([\?&]\w+=\w*)*$/,
  3: /^[a-zA-Z]+$/,
  17: /^[0-9]*$/,
  4: /^1[0-9]{10}$/,
  5: /^([a-zA-Z0-9._-])+@([a-zA-Z0-9_-])+(\.[a-zA-Z0-9_-])+/,
  7: /^([1-9]{1})(\d{11}|\d{15}|\d{16}|\d{17}|\d{18})$/,
  13: /(^[A-Za-z]+[0-9]+$)|(^[0-9]+[A-Za-z]+$)|(^[A-Za-z]+[0-9]+[A-Za-z]+$)/,
  12: /^[A-Za-z0-9]+$/,
  10: /^(((\d{3}-)?\d{8})|((\d{4}-)?\d{7,8})){1}$/,
  11: /^\d{8}$/,
  15: /^((2[0-4]\d|25[0-5]|[01]?\d\d?)\.){3}(2[0-4]\d|25[0-5]|[01]?\d\d?)$/,
  18: /(^\d{8}$)|(^1[0-9]{10}$)/,
};
var __idCard15 = /^[1-9]\d{5}\d{2}((0[1-9])|(10|11|12))(([0-2][1-9])|10|20|30|31)\d{3}$/;
var __idCard18 = /^[1-9]\d{5}(18|19|([23]\d))\d{2}((0[1-9])|(10|11|12))(([0-2][1-9])|10|20|30|31)\d{3}[0-9Xx]$/;

function __checkRegular(t, id, required) {
  if (t === null) t = '';
  if (typeof t === 'object' && !(t instanceof Array)) t = t.name;
  if (!required && !t) return true;
  var rule;
  if (id == 6 || id == 14) {
    if (t.length === 15) rule = __idCard15;
    else if (t.length === 18) rule = __idCard18;
    else if (id == 6) return false;
    else rule = /^([a-zA-z]|[0-9]){5,17}$/;
  } else {
    rule = __regulars[id];
    if (!rule) { __violate('格式校验 ' + id); return true; }
  }
  try { return rule.test(t); } catch (e) { return false; }
}

var __valueChecks = {
  dUserSearch: function (t) { return t.data && t.data.uid && t.data.name; },
  dCalendar: function (t) { return t.data && typeof t.data === 'object' ? t.data instanceof Date : !!t.data; },
  dCountryV2: function (t) { return t.data && t.data.length; },
  dRegion: function (t) { return !!(t.data && t.data.address); },
  dCount: function (t) { return t.data && t.data.value !== ''; },
  dRadio: function (t) { return t.data && t.data.value; },
  dSelect: function (t) { return t.data && t.data.value; },
  dSelectV2: function (t) { return t.data && t.data.length; },
};

function __hasValue(t) {
  if (!t) return false;
  if (__valueChecks[t.type]) return !!__valueChecks[t.type](t);
  if (t.data && typeof t.data === 'object') {
    for (var k in t.data) return true;
    return false;
  }
  return !!t.data;
}

function __wordLength(text, rulesLength) {
  text = String(text);
  if (rulesLength) {
    text = text.replace(/(\r\n+|\s+|　+)/g, '龘').replace(/龘+/g, '');
    var letters = text.match(/[a-zA-Z]/g);
    var rest = text.replace(/[a-zA-Z]/g, '');
    var n = (letters ? letters.length : 0) / rulesLength + (rest ? rest.length : 0) + '';
    return n.indexOf('.') !== -1 ? parseInt(n.split('.')[0]) + 1 : parseInt(n);
  }
  return text.length;
}

// 返回要用户改的地方：{formId, key, kind, message, blocking}。
function __check() {
  var out = [];
  __E.order.forEach(function (id) {
    var vm = __E.forms[id];
    var plugins = vm.plugin.plugins;
    __E.current = id;
    for (var key in plugins) {
      var p = plugins[key];
      if (!p.status || !p.status.isshow) continue;
      if (p.type === 'dRepeatTable') {
        (p.data || []).forEach(function (row, i) {
          var filled = false, missing = [];
          for (var col in row) {
            var def = vm.plugin.rtplugins[col];
            if (!def) continue;
            var cell = (p.rows && p.rows[i] && p.rows[i][col] && p.rows[i][col].status) || {};
            var probe = { type: def.type, data: row[col] };
            if (__hasValue(probe)) filled = true;
            var required = cell.required !== undefined ? cell.required : def.status.required;
            var shown = cell.isshow !== undefined ? cell.isshow : def.status.isshow;
            if (required && shown && !def.status.readonly && !__hasValue(probe)) missing.push(col);
          }
          if (filled || p.status.required) missing.forEach(function (col) {
            out.push({ formId: id, key: key, row: i, column: col, kind: 'required', blocking: true });
          });
        });
        continue;
      }
      if (p.status.required && !p.status.readonly && !__hasValue(p)) {
        out.push({ formId: id, key: key, kind: 'required', blocking: true });
      }
    }
    for (var vkey in plugins) {
      var v = plugins[vkey];
      if (v.type !== 'dValidate' || !v.status || v.status.readonly) continue;
      var d = v.attr.data;
      var hit = false;
      if (d.type == 2) {
        var kv = __keyValOf(vm, d);
        hit = d.rule.indexOf('$selfFunction') !== -1 && d.functionStr
          ? vm.helper.getFuncResult(d.rule, d.functionStr, kv, __copy(vm.plugin), id)
          : !!vm.helper.getResult(d.rule, kv, __copy(vm.plugin));
      } else if (d.type == 1) {
        var target = plugins[d.validateKey];
        if (target) hit = !__checkRegular(target.data, d.method, target.status.required);
      }
      if (hit) out.push({ formId: id, key: d.type == 1 ? d.validateKey : vkey, kind: 'validate', message: d.alert || '', blocking: d.errorlevel !== 1 });
    }
    for (var wkey in plugins) {
      var w = plugins[wkey];
      if ((w.type !== 'dInput' && w.type !== 'dmultiInputs') || !w.status || w.status.readonly || !w.status.isshow) continue;
      var a = w.attr.data;
      if (!(a.minWord || a.maxWord) || !w.data) continue;
      var n = __wordLength(w.data, a.rulesLength);
      var max = Number(a.maxWord), min = Number(a.minWord);
      var ok = max && min ? n <= max && n >= min : max ? n <= max : n >= min;
      if (!ok) out.push({ formId: id, key: wkey, kind: 'words', min: min || null, max: max || null, blocking: true });
    }
  });
  __E.current = null;
  return out;
}

// ---------------------------------------------------------------------------
// 给 Dart 的接口：都收 JSON 串、回 JSON 串

function __result(extra) {
  var forms = {};
  __E.order.forEach(function (id) {
    var vm = __E.forms[id];
    var plugins = {};
    for (var key in vm.plugin.plugins) {
      var p = vm.plugin.plugins[key];
      plugins[key] = { data: p.data, status: p.status, options: p.attr && p.attr.data ? p.attr.data.options : undefined, rows: p.rows };
    }
    forms[id] = { plugins: plugins, placeholders: __E.placeholders[id] || {} };
  });
  var out = { forms: forms, messages: __E.messages, alerts: __E.alerts, violations: __E.violations, notes: __E.notes, dataSources: __E.dsRequests };
  __E.messages = [];
  __E.alerts = [];
  __E.dsRequests = [];
  return JSON.stringify(Object.assign(out, extra || {}));
}

function engineLoad(specJson) {
  var spec = JSON.parse(specJson);
  __E.env = spec.env || {};
  spec.forms.forEach(function (f) {
    __E.forms[f.id] = __makeVm(f);
    __E.order.push(String(f.id));
  });
  __settle();
  return __result();
}

function engineSet(formId, key, valueJson) {
  var vm = __E.forms[formId];
  if (!vm || !vm.plugin.plugins[key]) throw new Error('没有控件 ' + formId + '.' + key);
  vm.plugin.plugins[key].data = JSON.parse(valueJson);
  __settle();
  return __result();
}

// 逐行取的数据源回来，照网页 setRpluginData 填进那一行：mapConfig 的每一列取结果
// 里对应的值（为假时写 ""），按 targetColumn 填值；twoKey 再填一次。
function __setRow(vm, data, list, row) {
  var table = vm.plugin.plugins[data.selectRetable];
  if (row === undefined || !table || !table.data || !table.data[row]) { __violate('逐行数据源找不到第 ' + row + ' 行'); return; }
  var rows = __copy(table.data);
  function put(column, value, targetColumn) {
    var tc = targetColumn ? targetColumn : data.targetColumn;
    if (tc != 1) { __violate('逐行数据源按 targetColumn ' + tc + ' 回填'); return; }
    rows[row][column] = value;
  }
  for (var column in (data.mapConfig || {})) {
    var conf = data.mapConfig[column];
    put(column, list[conf.key] ? list[conf.key] : '', conf.targetColumn);
    if (conf.twoKey) put(column, list[conf.twoKey] ? list[conf.twoKey] : '', conf.twoTargetColumn);
  }
  table.data = rows;
}

function engineDataSource(formId, key, responseJson, paramsJson) {
  __applyDataSource(String(formId), key, JSON.parse(responseJson), paramsJson ? JSON.parse(paramsJson) : undefined);
  __settle();
  return __result();
}

function engineCheck() {
  return __result({ problems: __check() });
}
