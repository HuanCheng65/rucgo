/// 看信那一页的脚本，见 mail_web.dart。
///
/// Dart 只调 `update({slots, tasks, open, title, translate})`；页面点了什么用 `act` 交回去，信里的链接用 `link`，
/// 标题的高度用 `title`。展开收起的动画、信的缩放都在这里。
const mailPageScript = r'''
const call = (...args) => window.flutter_inappwebview?.callHandler?.(...args);
const byId = (id) => document.getElementById(id);
const EASE = 'cubic-bezier(0.2, 0, 0, 1)';

// 高度从 from 走到 to，内容同时淡入或淡出。
const running = new WeakMap();
// 动到一半时此刻有多不透明，没在动是空。掉头时从这里接着走，不闪回起点。
const seen = (el) => running.has(el) ? +getComputedStyle(el).opacity : undefined;

function resize(el, from, to, opacity, done) {
  opacity = [seen(el) ?? opacity[0], opacity[1]];
  running.get(el)?.cancel();
  if (!DURATION || !el.animate) return done?.();
  el.style.overflow = 'hidden';
  const motion = el.animate(
    [{ height: from + 'px', opacity: opacity[0] }, { height: to + 'px', opacity: opacity[1] }],
    { duration: to ? DURATION : EXIT, easing: EASE },
  );
  running.set(el, motion);
  const end = () => { if (running.get(el) === motion) { running.delete(el); el.style.overflow = ''; } };
  motion.oncancel = end;
  motion.onfinish = () => { end(); done?.(); };
}

function fold(el, open) {
  const from = el.hidden ? 0 : el.offsetHeight;
  if (!open) {
    if (!el.hidden) resize(el, from, 0, [1, 0], () => { el.hidden = true; });
    return;
  }
  const opacity = seen(el) ?? 0;
  // 先停下来才量得出完整的高度。
  running.get(el)?.cancel();
  running.delete(el);
  el.hidden = false;
  fitAll(el);
  resize(el, from, el.offsetHeight, [opacity, 1]);
}

// 换掉一块里的内容，行尾的按钮、转圈、勾变了的那几个淡过去，别的不动。
function swap(el, html) {
  const ends = () => [...el.querySelectorAll('.pill, .end')];
  const before = ends().map((e) => e.outerHTML);
  el.innerHTML = html;
  if (!DURATION) return;
  ends().forEach((e, i) => {
    if (!before[i] || before[i] === e.outerHTML) return;
    // 同一个按钮开始忙、忙完：底还在，只有字淡出淡入。
    const words = e.matches('.pill') && before[i].startsWith('<button') ? e.querySelector('span') : null;
    const busy = words && e.classList.contains('busy');
    (words ?? e).animate([{ opacity: busy ? 1 : 0 }, { opacity: busy ? 0 : 1 }], { duration: PRESS, easing: EASE });
  });
}

// ---------------------------------------------------------------------------
// 有版式的信：各放在一个不许运行脚本的 iframe 里，内容多高它就多高，太宽的缩小
// ---------------------------------------------------------------------------

function mount(root) {
  for (const box of root.querySelectorAll('.mail[data-html]')) {
    const html = box.dataset.html;
    box.removeAttribute('data-html');
    const frame = document.createElement('iframe');
    frame.setAttribute('sandbox', 'allow-same-origin');
    frame.setAttribute('scrolling', 'no');
    box.append(frame);
    const doc = frame.contentDocument;
    doc.open();
    doc.write(html);
    doc.close();
    const style = doc.createElement('style');
    style.textContent = TRANSLATE_STYLE;
    doc.head.append(style);
    doc.addEventListener('click', (event) => {
      event.preventDefault();
      const link = event.target.closest?.('a[href]');
      if (!link) return;
      const href = link.getAttribute('href');
      if (!href.startsWith('#')) return call('link', link.href);
      const target = doc.getElementById(decodeURIComponent(href.slice(1)));
      target?.scrollIntoView({ behavior: DURATION ? 'smooth' : 'auto' });
    });
    let waiting = false;
    const later = () => {
      if (waiting) return;
      waiting = true;
      requestAnimationFrame(() => { waiting = false; fit(box); });
    };
    doc.addEventListener('load', later, true);
    new ResizeObserver(later).observe(doc.documentElement);
    fit(box);
  }
}

function fit(box) {
  const frame = box.querySelector('iframe');
  const width = box.clientWidth;
  if (!frame || !width) return;
  const { documentElement: root, body } = frame.contentDocument;
  frame.style.width = width + 'px';
  const wide = Math.max(root.scrollWidth, body.scrollWidth);
  const need = wide > width + 1 ? wide : width;
  frame.style.width = need + 'px';
  const height = Math.ceil(Math.max(root.getBoundingClientRect().height, body.scrollHeight));
  const scale = width / need;
  frame.style.height = height + 'px';
  frame.style.transform = scale < 1 ? `scale(${scale})` : '';
  box.style.height = Math.ceil(height * scale) + 'px';
  const full = box.nextElementSibling;
  if (full) full.hidden = scale >= 0.9;
}

const fitAll = (root) => root.querySelectorAll('.mail').forEach(fit);

// ---------------------------------------------------------------------------
// Dart 交来的变化
// ---------------------------------------------------------------------------

function update({ slots, tasks, open, title, translate }) {
  for (const [id, html] of Object.entries(slots)) {
    const el = byId(id);
    if (id.startsWith('bar')) {
      bar(el, html);
      continue;
    }
    if (!id.startsWith('body')) {
      const detailed = id.startsWith('head') && !el.querySelector('.details')?.hidden;
      const empty = !el.childElementCount;
      swap(el, html);
      // 附件要等信取回来才知道有没有：推开下面的，不是一下子冒出来。
      if (empty && el.offsetHeight) resize(el, 0, el.offsetHeight, [0, 1]);
      if (detailed) el.querySelector('.details').hidden = false;
      continue;
    }
    const from = el.offsetHeight;
    el.innerHTML = html;
    mount(el);
    translated(id.slice(4));
    if (el.offsetHeight) resize(el, from, el.offsetHeight, [0, 1]);
  }
  for (const [index, on] of Object.entries(open)) {
    const card = byId('card' + index);
    card.classList.toggle('open', on);
    fold(card.lastElementChild, on);
    if (!on) detail(card, false);
  }
  if (tasks) updateTasks(tasks);
  if (title !== undefined) rename(title);
  for (const [index, change] of Object.entries(translate ?? {})) translateTo(index, change);
}

// 「翻译」与「译文／对照／原文」。同一个控件只换选中的那一段，不重新出现。
function bar(el, html) {
  const next = document.createElement('div');
  next.innerHTML = html;
  const old = el.querySelector('.seg');
  const seg = next.querySelector('.seg');
  const from = el.offsetHeight;
  if (old && seg) {
    slide(old, [...seg.children].findIndex((b) => b.getAttribute('aria-pressed') === 'true'));
    el.querySelector('.stuck')?.remove();
    const stuck = next.querySelector('.stuck');
    if (stuck) el.append(stuck);
  } else {
    el.replaceChildren(...next.childNodes);
  }
  // 出现、收起时推开下面的正文。换成另一个控件时高度不变，它自己淡入。
  if (el.offsetParent && el.offsetHeight !== from) resize(el, from, el.offsetHeight, [from ? 1 : 0, 1]);
}

// 选中的那块底滑到第 at 个去。滑到一半又点了别的，从此刻的位置接着滑。
function slide(seg, at) {
  const was = seg.querySelector('[aria-pressed=true]');
  const now = seg.children[at];
  if (!now || was === now) return;
  const moved = was ? new DOMMatrix(getComputedStyle(was, '::before').transform).m41 : 0;
  for (const b of seg.children) b.setAttribute('aria-pressed', b === now);
  if (!was || !DURATION) return;
  now.animate(
    [{ transform: `translateX(${was.offsetLeft + moved - now.offsetLeft}px)`, width: was.offsetWidth + 'px' }, { transform: 'none', width: now.offsetWidth + 'px' }],
    { duration: DURATION, easing: EASE, pseudoElement: '::before' },
  );
}

function rename(text) {
  if (title.textContent === text) return;
  title.textContent = text;
  if (DURATION) title.firstChild && title.animate([{ opacity: 0 }, { opacity: title.style.opacity || 1 }], { duration: DURATION, easing: EASE });
}

// ---------------------------------------------------------------------------
// 翻译：带 data-t 的是一段，原来的内容留着，随时换得回去
// ---------------------------------------------------------------------------

const TRANSLATIONS = {};
const originals = new WeakMap();
const showing = new WeakMap();

// 正文与版式里的各段，按出现的次序。
function pieces(index) {
  const body = byId('body' + index);
  const inner = body.querySelector('.mail iframe')?.contentDocument;
  return [...(inner ?? body).querySelectorAll('[data-t]')];
}

function translateTo(index, { view, running, parts, clear }) {
  const old = TRANSLATIONS[index];
  const now = TRANSLATIONS[index] = { view, running, parts: { ...(clear ? {} : old?.parts), ...parts } };
  const body = byId('body' + index);
  const from = body.offsetHeight;
  // 换一种看法时整块一起变；译文陆续来时只有新的那段淡入。
  const whole = old && old.view !== view;
  translated(index, !whole && old?.running ? parts : null);
  if (whole && from) resize(body, from, body.offsetHeight, [0.3, 1]);
}

function translated(index, fresh) {
  const now = TRANSLATIONS[index];
  if (!now) return;
  const shown = now.view !== 'original';
  let waiting = now.running && shown;
  for (const el of pieces(index)) {
    if (!originals.has(el)) originals.set(el, el.innerHTML);
    const source = originals.get(el);
    const id = el.dataset.t;
    const part = shown ? now.parts[id] : undefined;
    let html = part ?? source;
    if (part !== undefined && now.view === 'both') {
      const same = document.createElement('div');
      same.innerHTML = source;
      const words = same.textContent.trim();
      same.innerHTML = part;
      // 本来就是这种语言的一段，不用写两遍。
      if (same.textContent.trim() !== words) html += '<span class="t-source">' + source + '</span>';
    }
    if ((showing.get(el) ?? source) !== html) el.innerHTML = html;
    showing.set(el, html);
    el.classList.toggle('t-both', html !== part && part !== undefined);
    const todo = now.running && shown && part === undefined;
    el.classList.toggle('t-wait', todo);
    el.classList.toggle('t-now', todo && waiting);
    if (todo) waiting = false;
    if (DURATION && fresh && id in fresh) el.animate([{ opacity: 0 }, { opacity: 1 }], { duration: DURATION, easing: EASE });
  }
  byId('body' + index).querySelectorAll('.mail').forEach(fit);
}

function updateTasks(tasks) {
  const box = byId('tasks');
  const keep = new Map(tasks);
  for (const el of [...box.children]) {
    if (el.dataset.gone) continue;
    if (keep.has(el.dataset.task)) continue;
    el.dataset.gone = '1';
    resize(el, el.offsetHeight, 0, [1, 0], () => el.remove());
  }
  for (const [id, html] of tasks) {
    const old = [...box.children].find((el) => el.dataset.task === id && !el.dataset.gone);
    if (old) {
      if (old.innerHTML !== html) swap(old, html);
      continue;
    }
    const el = document.createElement('div');
    el.dataset.task = id;
    el.innerHTML = html;
    box.append(el);
    resize(el, 0, el.offsetHeight, [0, 1]);
  }
}

// ---------------------------------------------------------------------------
// 点
// ---------------------------------------------------------------------------

function detail(card, on) {
  if (card.classList.contains('detailed') === on) return;
  card.classList.toggle('detailed', on);
  fold(card.querySelector('.details'), on);
}

document.addEventListener('click', (event) => {
  const el = event.target.closest('[data-do]');
  if (!el) return;
  const action = el.dataset.do;
  if (action === 'details') {
    const card = el.closest('.card');
    detail(card, !card.classList.contains('detailed'));
  } else if (action === 'quoted') {
    const rest = el.nextElementSibling;
    [el.textContent, el.dataset.hide] = [el.dataset.hide, el.textContent];
    fold(rest, rest.hidden);
  } else {
    call('act', action, el.dataset.at);
  }
});

// ---------------------------------------------------------------------------
// 标题：往下滚时先淡掉，停在半截就近吸到全露出或全收起，与原生的大标题一样
// ---------------------------------------------------------------------------

const title = document.querySelector('h1');
let still;
let touching = false;

function settle() {
  clearTimeout(still);
  if (touching) return;
  still = setTimeout(() => {
    const height = title.offsetHeight;
    const y = scrollY;
    if (y <= 0 || y >= height) return;
    if (document.documentElement.scrollHeight - innerHeight < height) return;
    scrollTo({ top: y < height / 2 ? 0 : height, behavior: DURATION ? 'smooth' : 'auto' });
  }, 120);
}

addEventListener('scroll', () => {
  title.style.opacity = Math.min(1, Math.max(0, 1 - scrollY / (title.offsetHeight * 0.4)));
  settle();
}, { passive: true });
addEventListener('touchstart', () => { touching = true; clearTimeout(still); }, { passive: true });
for (const name of ['touchend', 'touchcancel']) {
  addEventListener(name, (event) => { touching = event.touches.length > 0; settle(); }, { passive: true });
}

function start() {
  new ResizeObserver(() => call('title', title.offsetHeight)).observe(title);
  call('title', title.offsetHeight);
  call('ready');
}

addEventListener('resize', () => fitAll(document));
mount(document);
for (const [index, change] of Object.entries(START)) translateTo(index, change);
if (window.flutter_inappwebview?.callHandler) start();
else addEventListener('flutterInAppWebViewPlatformReady', start, { once: true });
''';
