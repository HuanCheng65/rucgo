/// 看信那一页的脚本，见 mail_web.dart。
///
/// Dart 只调 `update({slots, tasks, open})`；页面点了什么用 `act` 交回去，信里的链接用 `link`，
/// 标题的高度用 `title`。展开收起的动画、信的缩放都在这里。
const mailPageScript = r'''
const call = (...args) => window.flutter_inappwebview?.callHandler?.(...args);
const byId = (id) => document.getElementById(id);
const EASE = 'cubic-bezier(0.2, 0, 0, 1)';

// 高度从 from 走到 to，内容同时淡入或淡出。
const running = new WeakMap();
function resize(el, from, to, opacity, done) {
  running.get(el)?.cancel();
  if (!DURATION || !el.animate) return done?.();
  el.style.overflow = 'hidden';
  const motion = el.animate(
    [{ height: from + 'px', opacity: opacity[0] }, { height: to + 'px', opacity: opacity[1] }],
    { duration: DURATION, easing: EASE },
  );
  running.set(el, motion);
  const end = () => { if (running.get(el) === motion) { running.delete(el); el.style.overflow = ''; } };
  motion.oncancel = end;
  motion.onfinish = () => { end(); done?.(); };
}

function fold(el, open) {
  const from = el.hidden ? 0 : el.offsetHeight;
  running.get(el)?.cancel();
  if (!open) {
    if (!el.hidden) resize(el, from, 0, [1, 0], () => { el.hidden = true; });
    return;
  }
  el.hidden = false;
  fitAll(el);
  resize(el, from, el.offsetHeight, [0, 1]);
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

function update({ slots, tasks, open }) {
  for (const [id, html] of Object.entries(slots)) {
    const el = byId(id);
    if (!id.startsWith('body')) {
      const detailed = id.startsWith('head') && !el.querySelector('.details')?.hidden;
      el.innerHTML = html;
      if (detailed) el.querySelector('.details').hidden = false;
      continue;
    }
    const from = el.offsetHeight;
    el.innerHTML = html;
    mount(el);
    if (el.offsetHeight) resize(el, from, el.offsetHeight, [0, 1]);
  }
  for (const [index, on] of Object.entries(open)) {
    const card = byId('card' + index);
    card.classList.toggle('open', on);
    fold(card.lastElementChild, on);
    if (!on) detail(card, false);
  }
  if (tasks) updateTasks(tasks);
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
      old.innerHTML = html;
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
if (window.flutter_inappwebview?.callHandler) start();
else addEventListener('flutterInAppWebViewPlatformReady', start, { once: true });
''';
