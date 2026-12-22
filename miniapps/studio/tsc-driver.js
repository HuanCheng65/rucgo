// 在 QuickJS 里跑 tsc 的类型检查：内存里的编译宿主，选项同 miniapps/tsconfig.json。
// 跟在 typescript.js 后面加载（它定义全局 ts）。lib 的语法树解析一次就留着，第二次起快一些。
globalThis.__tscCheck = function (filesJson) {
  var files = JSON.parse(filesJson);
  var cache = globalThis.__tscLibCache || (globalThis.__tscLibCache = {});
  var options = {
    target: ts.ScriptTarget.ES2020,
    module: ts.ModuleKind.ESNext,
    moduleResolution: ts.ModuleResolutionKind.Bundler,
    strict: true,
    noEmit: true,
    jsx: ts.JsxEmit.React,
    jsxFactory: '__h',
    jsxFragmentFactory: '__Fragment',
    allowImportingTsExtensions: true,
    types: [],
    baseUrl: '/',
    paths: { rucgo: ['/sdk/rucgo.ts'], 'rucgo/ui': ['/sdk/ui.ts'] },
  };
  var isLib = function (name) { return name.indexOf('/lib/') === 0; };
  var host = {
    getSourceFile: function (name, languageVersion) {
      var text = files[name];
      if (text == null) return undefined;
      if (isLib(name) && cache[name]) return cache[name];
      var sf = ts.createSourceFile(name, text, languageVersion);
      if (isLib(name)) cache[name] = sf;
      return sf;
    },
    getDefaultLibFileName: function () { return '/lib/lib.es2022.d.ts'; },
    getDefaultLibLocation: function () { return '/lib'; },
    writeFile: function () {},
    getCurrentDirectory: function () { return '/app'; },
    getCanonicalFileName: function (f) { return f; },
    useCaseSensitiveFileNames: function () { return true; },
    getNewLine: function () { return '\n'; },
    fileExists: function (f) { return Object.prototype.hasOwnProperty.call(files, f); },
    readFile: function (f) { return files[f]; },
    directoryExists: function () { return true; },
    getDirectories: function () { return []; },
  };
  // /sdk 下的 .d.ts 也作根：apps.d.ts 里是别的应用的 declare module 'app:<id>'。
  var roots = Object.keys(files).filter(function (f) {
    return (f.indexOf('/app/') === 0 && /\.tsx?$/.test(f) && !/\.test\.tsx?$/.test(f)) ||
      (f.indexOf('/sdk/') === 0 && /\.d\.ts$/.test(f));
  });
  var started = Date.now();
  var program = ts.createProgram(roots, options, host);
  var problems = ts.getPreEmitDiagnostics(program).map(function (d) {
    var where = '';
    if (d.file) {
      var pos = d.file.getLineAndCharacterOfPosition(d.start || 0);
      where = d.file.fileName.replace(/^\/app\//, '') + ':' + (pos.line + 1) + ':' + (pos.character + 1);
    }
    return { where: where, message: ts.flattenDiagnosticMessageText(d.messageText, '\n') };
  });
  return JSON.stringify({ ms: Date.now() - started, problems: problems });
};
