// 从 SDK 源码生成一页索引（/docs/sdk.md）：每个导出一行，签名 + 说明首句。
// 写应用的模型先看索引，要细节再去读 /sdk 下的源码（「用到时再读」）。
import ts from 'typescript';
import { join } from 'node:path';

const oneLine = (s) => s.replace(/\s+/g, ' ').trim();
const firstSentence = (s) => {
  const t = oneLine(s);
  const m = /^(.+?[。；]|.+?$)/.exec(t);
  return m ? m[1].replace(/[。；]$/, '') : t;
};

export function sdkIndex(sdkDir) {
  const files = ['rucgo.ts', 'ui.ts'].map((f) => join(sdkDir, f));
  const program = ts.createProgram(files, {
    target: ts.ScriptTarget.ES2020, strict: true, jsx: ts.JsxEmit.React, jsxFactory: '__h',
    allowImportingTsExtensions: true, noEmit: true, types: [], lib: ['lib.es2022.d.ts'],
  });
  const checker = program.getTypeChecker();
  const flags = ts.TypeFormatFlags.NoTruncation | ts.TypeFormatFlags.UseSingleQuotesForStringLiteralType;
  const out = [];
  for (const file of files) {
    const sf = program.getSourceFile(file);
    const mod = checker.getSymbolAtLocation(sf);
    const lines = [];
    for (const sym of checker.getExportsOfModule(mod)) {
      const name = sym.getName();
      const real = sym.flags & ts.SymbolFlags.Alias ? checker.getAliasedSymbol(sym) : sym;
      const doc = firstSentence(ts.displayPartsToString(real.getDocumentationComment(checker)));
      const decl = real.valueDeclaration ?? real.declarations?.[0];
      if (!decl) continue;
      if (!(real.flags & ts.SymbolFlags.Value)) continue; // 类型在源码里看
      const type = checker.getTypeOfSymbolAtLocation(real, decl);
      const props = type.getProperties();
      const callable = type.getCallSignatures().length > 0;
      // 能力对象（card、notify…）：逐个成员一行。
      if (!callable && props.length && ts.isVariableDeclaration(decl) && decl.initializer && ts.isObjectLiteralExpression(decl.initializer)) {
        if (doc) lines.push(`${name}：${doc}`);
        for (const p of props) {
          const pt = checker.getTypeOfSymbolAtLocation(p, decl);
          const pdoc = firstSentence(ts.displayPartsToString(p.getDocumentationComment(checker)));
          lines.push(`- ${name}.${p.getName()}${sig(pt)}${pdoc ? `  // ${pdoc}` : ''}`);
        }
        continue;
      }
      lines.push(`- ${name}${callable ? sig(type) : ': ' + clip(checker.typeToString(type, decl, flags))}${doc ? `  // ${doc}` : ''}`);
    }
    out.push(`## ${file.endsWith('ui.ts') ? "rucgo/ui（界面组件，源码 /sdk/ui.ts）" : "rucgo（数据、能力、页面，源码 /sdk/rucgo.ts）"}\n\n${lines.join('\n')}`);
    function sig(t) {
      const s = t.getCallSignatures()[0];
      if (!s) return ': ' + clip(checker.typeToString(t, undefined, flags));
      const str = checker.signatureToString(s, undefined, flags);
      return clip(str.replace(/^</, '<'));
    }
  }
  return out.join('\n\n') + '\n';
}

function clip(s) {
  const t = oneLine(s);
  return t.length > 160 ? t.slice(0, 159) + '…' : t;
}
