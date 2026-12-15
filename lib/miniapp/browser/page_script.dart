/// 装进网页里的辅助脚本（window.__rucgo）：给元素编号、列出页面、算点哪里、填表。
///
/// 每次用前都先跑一遍：页面换了它就没了，装过的不重装。编号跟着元素走，同一页里再列一次
/// 编号不变；页面换了从 e1 重新编。
library;

const pageScript = r'''
(() => {
  if (window.__rucgo && window.__rucgo.v === 1) return;
  const R = (window.__rucgo = { v: 1, next: 1, ids: new WeakMap(), refs: new Map() });
  const SKIP = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'HEAD', 'META', 'LINK', 'TITLE']);
  const SVG = 'http://www.w3.org/2000/svg';
  const ROLES = new Set(['button', 'link', 'checkbox', 'radio', 'tab', 'menuitem', 'menuitemcheckbox', 'menuitemradio',
    'option', 'switch', 'combobox', 'textbox', 'searchbox', 'slider', 'spinbutton', 'treeitem']);
  const clean = (s) => (s || '').replace(/\s+/g, ' ').trim();
  const cut = (s, n) => (s.length > n ? s.slice(0, n) + '…' : s);
  const q = (s) => JSON.stringify(s);
  const style = (el) => el.ownerDocument.defaultView.getComputedStyle(el);

  const ref = (el) => {
    let id = R.ids.get(el);
    if (!id) {
      id = 'e' + R.next++;
      R.ids.set(el, id);
      R.refs.set(id, new WeakRef(el));
    }
    return id;
  };
  R.get = (id) => {
    const el = R.refs.get(String(id).replace(/^@/, ''))?.deref();
    return el && el.isConnected ? el : null;
  };
  const pick = (target) => (/^@?e\d+$/.test(target) ? R.get(target) : document.querySelector(target));

  const shortUrl = (u) => {
    try {
      const x = new URL(u, location.href);
      return x.origin === location.origin ? x.pathname + x.search + x.hash : x.href;
    } catch (e) {
      return u;
    }
  };

  const role = (el) => {
    const r = el.getAttribute('role');
    if (r && ROLES.has(r)) return r;
    const t = el.tagName;
    if (t === 'A' && el.hasAttribute('href')) return 'link';
    if (t === 'BUTTON' || t === 'SUMMARY') return 'button';
    if (t === 'SELECT') return 'select';
    if (t === 'TEXTAREA') return 'textbox';
    if (t === 'INPUT') {
      const ty = (el.type || 'text').toLowerCase();
      if (ty === 'hidden') return null;
      if (['button', 'submit', 'reset', 'image'].includes(ty)) return 'button';
      if (ty === 'checkbox' || ty === 'radio') return ty;
      if (ty === 'file') return 'file';
      if (ty === 'range') return 'slider';
      return 'textbox';
    }
    if (el.isContentEditable && !(el.parentElement && el.parentElement.isContentEditable)) return 'textbox';
    if (el.hasAttribute('onclick')) return 'clickable';
    return null;
  };
  // 没写成按钮、链接，只是鼠标放上去变成手指的（老系统常见：div 上用脚本绑点击）。
  const pointer = (el, cs, parentCursor) =>
    cs.cursor === 'pointer' && parentCursor !== 'pointer' && !['LABEL', 'BODY', 'HTML'].includes(el.tagName);

  const label = (el) => {
    const al = el.getAttribute('aria-label');
    if (al && clean(al)) return clean(al);
    const lb = el.getAttribute('aria-labelledby');
    if (lb) {
      const s = clean(lb.split(/\s+/).map((i) => el.ownerDocument.getElementById(i)?.innerText || '').join(' '));
      if (s) return s;
    }
    if (el.labels && el.labels.length) {
      const s = clean(el.labels[0].innerText);
      if (s) return s;
    }
    return '';
  };
  const name = (el, r) => {
    let n = label(el);
    if (!n) {
      if (el.tagName === 'INPUT' && ['button', 'submit', 'reset'].includes(el.type)) n = el.value;
      else if (el.tagName === 'INPUT' && el.type === 'image') n = el.alt;
      else if (['textbox', 'select', 'file', 'slider'].includes(r)) n = el.placeholder || '';
      else n = el.innerText;
    }
    if (!clean(n)) {
      n = el.getAttribute('title') || el.querySelector?.('img[alt]')?.alt || '';
    }
    return cut(clean(n), 80);
  };
  const state = (el, r) => {
    const bits = [];
    const t = el.tagName;
    if (t === 'INPUT' || t === 'TEXTAREA') {
      if (r === 'checkbox' || r === 'radio') bits.push(el.checked ? '已选' : '未选');
      else if (el.type === 'password') bits.push(el.value ? '=（已填密码）' : '= ""');
      else if (r !== 'button' && r !== 'file') bits.push('= ' + q(cut(el.value, 100)));
    } else if (t === 'SELECT') {
      const o = el.selectedOptions[0];
      bits.push('= ' + q(o ? clean(o.text) : ''));
      const opts = [...el.options].slice(0, 30).map((o) => clean(o.text));
      bits.push('选项：' + opts.join(' | ') + (el.options.length > 30 ? ' …共 ' + el.options.length + ' 项' : ''));
    } else if (['checkbox', 'radio', 'switch', 'tab', 'option'].includes(r)) {
      const c = el.getAttribute('aria-checked') ?? el.getAttribute('aria-selected');
      if (c) bits.push(c === 'true' ? '已选' : '未选');
    } else if (r === 'textbox') {
      bits.push('= ' + q(cut(clean(el.innerText), 100)));
    }
    if (el.disabled || el.getAttribute('aria-disabled') === 'true') bits.push('不可用');
    if (el.readOnly) bits.push('只读');
    const nm = el.getAttribute('name');
    if (nm && /^(INPUT|SELECT|TEXTAREA)$/.test(t)) bits.push('name=' + nm);
    if (t === 'A') {
      const h = el.getAttribute('href');
      if (h && h !== '#') bits.push('-> ' + cut(/^javascript:/i.test(h) ? h : shortUrl(el.href), 150));
    }
    return bits.join(' ');
  };
  const item = (el, r) => {
    const s = state(el, r);
    return '@' + ref(el) + ' ' + r + ' ' + q(name(el, r)) + (s ? ' ' + s : '');
  };
  const kids = (el) => {
    if (el.tagName === 'SLOT') {
      const a = el.assignedNodes({ flatten: true });
      return a.length ? a : el.childNodes;
    }
    return el.shadowRoot ? el.shadowRoot.childNodes : el.childNodes;
  };
  const gone = (el, cs) => cs.display === 'none' || (cs.display !== 'contents' && el.getClientRects().length === 0);

  // 一块东西写成一行：文字和里面能操作的元素（[@e3 link "详情"]）。
  const inline = (node, parentCursor, n = 200) => {
    const out = [];
    const rec = (x, pc) => {
      if (x.nodeType === 3) {
        if (x.data.trim()) out.push(clean(x.data));
        return;
      }
      if (x.nodeType !== 1 || SKIP.has(x.tagName) || x.namespaceURI === SVG) return;
      const cs = style(x);
      if (cs.display === 'none' || cs.visibility === 'hidden') return;
      let r = role(x);
      if (!r && pointer(x, cs, pc)) r = 'clickable';
      if (r) {
        out.push('[' + item(x, r) + ']');
        return;
      }
      if (x.tagName === 'IMG' && x.alt) out.push('[图 ' + q(clean(x.alt)) + ']');
      for (const c of kids(x)) rec(c, cs.cursor);
    };
    for (const c of kids(node)) rec(c, parentCursor);
    return cut(out.join(' '), n);
  };

  R.snapshot = (target, maxLines, maxChars) => {
    const root = target ? pick(target) : document.body || document.documentElement;
    if (!root) return { error: '找不到 ' + target };
    const lines = [];
    let chars = 0;
    let full = false;
    const emit = (d, s) => {
      if (full) return;
      const l = '  '.repeat(Math.min(d, 8)) + s;
      if (lines.length >= maxLines || chars + l.length > maxChars) {
        full = true;
        return;
      }
      lines.push(l);
      chars += l.length + 1;
    };
    let buf = [];
    let bufDepth = 0;
    const flush = () => {
      const t = clean(buf.join(' '));
      buf = [];
      if (t) emit(bufDepth, cut(t, 500));
    };
    const text = (d, s) => {
      if (!buf.length) bufDepth = d;
      buf.push(s);
    };
    const dataTable = (t) =>
      !t.querySelector('table') && [...t.rows].every((row) => [...row.cells].every((c) => (c.innerText || '').length < 200));
    const table = (t, d, cursor) => {
      const rows = [...t.rows].filter((row) => !gone(row, style(row)));
      const cap = t.caption ? clean(t.caption.innerText) : '';
      emit(d, '表格' + (cap ? ' ' + q(cap) : '') + '（' + rows.length + ' 行）');
      const shown = rows.slice(0, 40);
      for (const row of shown) {
        emit(d + 1, '| ' + [...row.cells].map((c) => inline(c, cursor, 120)).join(' | ') + ' |');
      }
      if (rows.length > shown.length) emit(d + 1, '……还有 ' + (rows.length - shown.length) + ' 行没列出');
    };
    const walk = (node, d, parentCursor) => {
      if (full) return;
      if (node.nodeType === 3) {
        if (node.data.trim()) text(d, node.data);
        return;
      }
      if (node.nodeType !== 1) return;
      const el = node;
      const tag = el.tagName;
      if (SKIP.has(tag) || el.namespaceURI === SVG) return;
      const cs = style(el);
      if (cs.display === 'none') return;
      // visibility: hidden 的元素自己不显示，里面的可以单独设成显示。
      const hidden = cs.visibility === 'hidden' || cs.visibility === 'collapse';
      if (!hidden && cs.display !== 'contents' && el.getClientRects().length === 0) return;
      if (!hidden) {
        let r = role(el);
        if (!r && pointer(el, cs, parentCursor)) r = 'clickable';
        if (r) {
          flush();
          emit(d, item(el, r));
          // 整张卡片能点的，名字只有开头，里面的内容另外列。
          if (!['clickable', 'link', 'tab', 'option', 'menuitem', 'treeitem'].includes(r)) return;
          if (clean(el.innerText).length <= 80) return;
          for (const c of kids(el)) walk(c, d + 1, cs.cursor);
          flush();
          return;
        }
        if (/^H[1-6]$/.test(tag)) {
          flush();
          const t = inline(el, cs.cursor);
          if (t) emit(d, '#'.repeat(+tag[1]) + ' ' + t);
          return;
        }
        if (tag === 'TABLE' && dataTable(el)) {
          flush();
          table(el, d, cs.cursor);
          return;
        }
        if (tag === 'IFRAME' || tag === 'FRAME') {
          flush();
          let doc = null;
          try {
            doc = el.contentDocument;
          } catch (e) {}
          if (!doc) {
            emit(d, '框架（跨域，看不到里面）' + (el.src ? ' src=' + cut(shortUrl(el.src), 150) : ''));
            return;
          }
          emit(d, '框架 ' + q(el.name || el.id || '') + ' 地址 ' + cut(shortUrl(doc.location.href), 150));
          const body = doc.body || doc.documentElement;
          if (body) walk(body, d + 1, 'auto');
          flush();
          return;
        }
        if (tag === 'IMG') {
          const alt = clean(el.alt);
          if (alt) text(d, '[图 ' + q(alt) + ']');
          else if (/captcha|verify|yzm|kaptcha|checkcode|validate/i.test(el.src)) text(d, '[图：像是验证码]');
          return;
        }
        if (tag === 'FORM' || tag === 'DIALOG' || /^(dialog|alertdialog)$/.test(el.getAttribute('role') || '')) {
          flush();
          if (tag === 'FORM') {
            const a = el.getAttribute('action');
            emit(d, '表单' + (a ? ' -> ' + cut(shortUrl(el.action), 150) : '') + ' ' + (el.method || 'get').toUpperCase());
          } else {
            emit(d, '对话框' + (label(el) ? ' ' + q(label(el)) : ''));
          }
          for (const c of kids(el)) walk(c, d + 1, cs.cursor);
          flush();
          return;
        }
      }
      const block = !/^inline/.test(cs.display) && cs.display !== 'contents';
      if (block || tag === 'BR') flush();
      for (const c of kids(el)) walk(c, d, cs.cursor);
      if (block) flush();
    };
    walk(root, 0, 'auto');
    flush();
    return { text: lines.join('\n'), cut: full };
  };

  // 点哪里：滚到中间，算出在整页（顶层窗口）里的坐标，看有没有被别的东西挡住。
  R.point = (id) => {
    const el = R.get(id);
    if (!el) return { error: 'gone' };
    const r = role(el) || 'clickable';
    const what = item(el, r);
    el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
    const box = [...el.getClientRects()].find((b) => b.width > 0 && b.height > 0);
    if (!box) return { what, x: null };
    let x = box.left + box.width / 2;
    let y = box.top + box.height / 2;
    const hit = el.ownerDocument.elementFromPoint(x, y);
    let cover = null;
    if (hit && hit !== el && !el.contains(hit) && !hit.contains(el)) {
      cover = hit.tagName.toLowerCase() + (hit.id ? '#' + hit.id : '') +
        (typeof hit.className === 'string' && hit.className.trim() ? '.' + hit.className.trim().split(/\s+/).join('.') : '');
      const t = clean(hit.innerText || '');
      if (t) cover += ' ' + q(cut(t, 40));
    }
    let win = el.ownerDocument.defaultView;
    while (win && win !== window.top && win.frameElement) {
      const fe = win.frameElement;
      const fr = fe.getBoundingClientRect();
      const fs = win.parent.getComputedStyle(fe);
      x += fr.left + fe.clientLeft + parseFloat(fs.paddingLeft || '0');
      y += fr.top + fe.clientTop + parseFloat(fs.paddingTop || '0');
      win = win.parent;
    }
    const inside = x >= 0 && y >= 0 && x <= window.innerWidth && y <= window.innerHeight;
    return { what, x: inside ? x : null, y, cover };
  };
  // 不在屏幕上、没有大小的，只能用脚本点。
  R.clickByScript = (id) => {
    const el = R.get(id);
    if (!el) return false;
    el.click();
    return true;
  };

  // 填之前：判断是什么输入，文字框就聚焦、选中原有内容（接着输入的字替换它）。
  R.prepFill = (id) => {
    const el = R.get(id);
    if (!el) return { error: 'gone' };
    const what = item(el, role(el) || 'clickable');
    const t = el.tagName;
    if (t === 'SELECT') return { kind: 'select', what };
    if (t === 'INPUT') {
      const ty = (el.type || 'text').toLowerCase();
      if (ty === 'checkbox' || ty === 'radio') return { kind: 'check', checked: el.checked, what };
      if (['button', 'submit', 'reset', 'image', 'file', 'hidden'].includes(ty)) return { kind: 'no', what };
      if (['date', 'time', 'datetime-local', 'month', 'week', 'color', 'range'].includes(ty)) return { kind: 'set', what };
    } else if (t !== 'TEXTAREA' && !el.isContentEditable) {
      return { kind: 'no', what };
    }
    if (el.disabled || el.readOnly) return { kind: 'no', what };
    el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
    el.focus();
    if (t !== 'INPUT' && t !== 'TEXTAREA') {
      const doc = el.ownerDocument;
      const range = doc.createRange();
      range.selectNodeContents(el);
      const sel = doc.getSelection();
      sel.removeAllRanges();
      sel.addRange(range);
    } else {
      try {
        el.select();
      } catch (e) {}
    }
    const focused = el.ownerDocument.activeElement === el;
    return { kind: 'text', what, focused, empty: t === 'INPUT' || t === 'TEXTAREA' ? el.value === '' : !el.textContent };
  };
  // 下拉框选一项、日期这类直接设值，和用户改了一样发 input、change。
  R.choose = (id, v) => {
    const el = R.get(id);
    if (!el) return { error: 'gone' };
    const win = el.ownerDocument.defaultView;
    if (el.tagName === 'SELECT') {
      const opts = [...el.options];
      const o = opts.find((o) => o.value === v) || opts.find((o) => clean(o.text) === v) ||
        opts.find((o) => clean(o.text).includes(v));
      if (!o) {
        return {
          error: 'option',
          options: opts.slice(0, 50).map((o) => clean(o.text) + (o.value !== clean(o.text) ? '（值 ' + o.value + '）' : '')),
        };
      }
      el.focus();
      el.value = o.value;
    } else {
      const setter = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(el), 'value')?.set;
      if (setter) setter.call(el, v);
      else el.value = v;
    }
    el.dispatchEvent(new win.Event('input', { bubbles: true }));
    el.dispatchEvent(new win.Event('change', { bubbles: true }));
    return { value: el.tagName === 'SELECT' ? clean(el.selectedOptions[0]?.text || '') : el.value };
  };
  // 一个元素在哪、所在表单里已经填了什么：写给授权核对看的那句话用。没给编号时看现在有
  // 焦点的元素（按键）。
  R.context = (id) => {
    let el = id ? R.get(id) : document.activeElement;
    if (!id) {
      while (el && el.shadowRoot && el.shadowRoot.activeElement) el = el.shadowRoot.activeElement;
      while (el && (el.tagName === 'IFRAME' || el.tagName === 'FRAME')) {
        try {
          el = el.contentDocument.activeElement;
        } catch (e) {
          break;
        }
      }
      if (el && (el.tagName === 'BODY' || el.tagName === 'HTML')) el = null;
    }
    if (!el) return id ? { error: 'gone' } : {};
    const r = role(el) || 'clickable';
    const heading = (box) => clean(box.getAttribute('aria-label') ||
      box.querySelector('h1,h2,h3,h4,h5,h6,legend,caption,[class*=title],[class*=header]')?.innerText || '');
    const places = [];
    const dlg = el.closest('dialog,[role=dialog],[role=alertdialog],.modal,.layui-layer,.el-dialog,.ant-modal');
    if (dlg) places.push('弹窗' + (heading(dlg) ? '「' + cut(heading(dlg), 40) + '」' : ''));
    const form = el.form || el.closest('form');
    if (form && !(dlg && dlg.contains(form))) {
      const h = heading(form);
      places.push('表单' + (h ? '「' + cut(h, 40) + '」' : ''));
    }
    const row = el.closest('tr');
    if (row) {
      const cells = clean([...row.cells].filter((c) => !c.contains(el)).map((c) => c.innerText).join(' '));
      if (cells) places.push('表格行「' + cut(cells, 80) + '」');
    }
    const filled = [];
    const box = form || dlg;
    if (box) {
      for (const f of box.querySelectorAll('input,select,textarea')) {
        if (filled.length >= 12) break;
        const ty = (f.type || '').toLowerCase();
        if (f === el || ['hidden', 'button', 'submit', 'reset', 'image', 'file'].includes(ty)) continue;
        const fr = role(f) || 'textbox';
        const n = name(f, fr) || f.getAttribute('name') || '';
        let v;
        if (ty === 'password') v = f.value ? '（已填密码）' : '';
        else if (ty === 'checkbox' || ty === 'radio') {
          if (!f.checked) continue;
          v = '已选';
        } else if (f.tagName === 'SELECT') v = clean(f.selectedOptions[0]?.text || '');
        else v = cut(clean(f.value), 60);
        if (v) filled.push(cut(n, 30) + '=' + v);
      }
    }
    return { what: name(el, r), role: r, place: places.join('，'), filled };
  };
  // 文字框里现在的值（填完核对）。
  R.value = (id) => {
    const el = R.get(id);
    if (!el) return null;
    if (el.type === 'password') return el.value ? '（已填密码）' : '';
    return 'value' in el && el.tagName !== 'BUTTON' ? el.value : el.innerText;
  };

  R.source = (target) => {
    if (!target) return document.documentElement.outerHTML;
    const el = pick(target);
    if (!el) return { error: '找不到 ' + target };
    if (el.tagName === 'IFRAME' || el.tagName === 'FRAME') {
      try {
        if (el.contentDocument) return el.contentDocument.documentElement.outerHTML;
      } catch (e) {}
      return { error: '这个框架是跨域的，看不到里面；地址是 ' + el.src + '，可以直接 rucgo web open 它' };
    }
    return el.outerHTML;
  };
})()
''';
