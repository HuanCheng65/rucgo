// 取快递：读取件短信，把取件码放在手边（常驻通知），快到期时提醒。
// 2026-12-11 Echo 定：不按下课时间提醒，只按截止时间；第一版不用定位。
// 取完一般不会再来短信（Echo），所以「已取」主要靠人点：通知上直接有按钮；忘了点的，
// 过了截止时间一天、或没有截止时间放了 7 天，自动收进历史。少数快递柜会发「已取出」，照样认。
import { store, notify, sms, clipboard, onNotificationAction } from '../sdk/rucgo.js';
import { Page, Section, Row, Chips, Button, Message, Toggle, Field, Stack, Box, Text, Spacer, Menu } from '../sdk/ui.js';
import { parseSms, KEYWORDS } from './parse.js';
import { archiveStale, pinActions, applyAction } from './logic.js';

const DEFAULTS = { pin: true, remindAt: '18:00' };

function dayDiff(a, b) {
  const d = (x) => new Date(x.getFullYear(), x.getMonth(), x.getDate()).getTime();
  return Math.round((d(a) - d(b)) / 86400e3);
}

function pad(n) { return String(n).padStart(2, '0'); }

/** 截止时间写给人看：今天 18:00 前、明天前、12月13日前。 */
export function dueLabel(iso, now = new Date()) {
  if (!iso) return null;
  const at = new Date(iso);
  const diff = dayDiff(at, now);
  const time = at.getHours() === 23 && at.getMinutes() === 59 ? '' : ` ${pad(at.getHours())}:${pad(at.getMinutes())}`;
  if (diff < 0) return '已过期';
  if (diff === 0) return `今天${time}前`;
  if (diff === 1) return `明天${time}前`;
  return `${at.getMonth() + 1}月${at.getDate()}日前`;
}

/** 把新读到的短信并进清单。短信按时间旧到新处理；seen 里的（处理过的）跳过。 */
export function merge(list, messages, seen = {}) {
  const next = list.slice();
  const sorted = messages.slice().sort((a, b) => (a.at < b.at ? -1 : 1));
  for (const m of sorted) {
    if (seen[m.id]) continue;
    const r = parseSms(m.body, new Date(m.at));
    if (!r) continue;
    const id = 'sms' + m.id;
    if (r.kind === 'arrived') {
      if (next.some((p) => p.id === id || (p.status === 'todo' && p.code === r.code))) continue;
      next.push({ id, code: r.code, station: r.station, carrier: r.carrier, deadline: r.deadline,
        arrivedAt: m.at, status: 'todo', text: m.body });
    } else if (r.code) {
      const hit = next.find((p) => p.status === 'todo' && p.code === r.code);
      if (hit) Object.assign(hit, { status: r.kind === 'picked' ? 'done' : 'returned', doneAt: m.at });
    }
  }
  return next;
}

/** 到期提醒的时刻：截止那天的提醒时间；截止比它早就提前两小时；已经过去就不提醒。 */
export function remindTime(deadline, remindAt, now = new Date()) {
  const due = new Date(deadline);
  const [h, m] = remindAt.split(':').map(Number);
  let at = new Date(due.getFullYear(), due.getMonth(), due.getDate(), h, m);
  if (at >= due) at = new Date(due.getTime() - 2 * 3600e3);
  return at > now ? at : null;
}

async function syncNotifications(parcels, settings) {
  const todo = parcels.filter((p) => p.status === 'todo');
  if (settings.pin && todo.length) {
    await notify.pin('codes', todo.length === 1 ? todo[0].code : `${todo.length} 件待取`,
      todo.map((p) => [p.code, p.station].filter(Boolean).join('  ')).join('\n'), pinActions(todo));
  } else {
    await notify.cancel('codes');
  }
  for (const p of parcels) {
    const at = p.status === 'todo' && p.deadline ? remindTime(p.deadline, settings.remindAt) : null;
    if (at) {
      await notify.schedule('due-' + p.id, at, `${p.code} ${dueLabel(p.deadline, at)}取`, p.station || '',
        [{ id: 'done:' + p.id, label: '已取' }]);
    }
    else await notify.cancel('due-' + p.id);
  }
}

export default function App() {
  const [parcels, setParcels] = useState(null);
  const [settings, setSettings] = useState(DEFAULTS);
  const [tab, setTab] = useState('todo');
  const [open, setOpen] = useState(null);
  const [showSettings, setShowSettings] = useState(false);
  const [problem, setProblem] = useState(null);
  const [hint, setHint] = useState(null);

  const save = useCallback((next, s) => {
    setParcels(next);
    store.set('parcels', next);
    syncNotifications(next, s).catch((e) => console.error('通知', e.code, e.message));
  }, []);

  useEffect(() => {
    (async () => {
      const [saved, savedSettings, savedSeen] = await Promise.all([
        store.get('parcels'), store.get('settings'), store.get('seen')]);
      const s = { ...DEFAULTS, ...(savedSettings || {}) };
      setSettings(s);
      let list = archiveStale(saved || []);
      setParcels(list);
      try {
        // 每次都回看最近 14 天：权限是后来才给全的（比如通知类短信），以前的也能补上。
        // 处理过的短信记下编号，删掉的件不会再冒出来。
        const since = new Date(Date.now() - 14 * 86400e3).toISOString();
        const messages = await sms.list({ since, contains: KEYWORDS, limit: 200 });
        const seen = {};
        for (const [id, at] of Object.entries(savedSeen || {})) if (at >= since) seen[id] = at;
        list = archiveStale(merge(list, messages, seen));
        for (const m of messages) seen[m.id] = m.at;
        store.set('seen', seen);
        save(list, s);
      } catch (e) {
        setProblem(e.code);
        save(list, s);
      }
    })();
  }, []);

  // 通知上的按钮。读完存储才注册，之前点的运行时会排着。
  const latest = useRef(null);
  latest.current = { parcels, settings };
  const loaded = parcels !== null;
  useEffect(() => {
    if (!loaded) return undefined;
    return onNotificationAction((id) => {
      const { parcels: list, settings: s } = latest.current;
      save(applyAction(list, id), s);
    });
  }, [loaded]);

  if (parcels === null) return <Page title="取快递" />;

  const todo = parcels.filter((p) => p.status === 'todo')
    .sort((a, b) => (a.deadline || '9') < (b.deadline || '9') ? -1 : 1);
  const done = parcels.filter((p) => p.status !== 'todo')
    .sort((a, b) => (a.doneAt || '') > (b.doneAt || '') ? -1 : 1).slice(0, 30);
  const shown = tab === 'todo' ? todo : done;
  const first = todo[0];

  const mark = (p, status) => {
    setOpen(null);
    const now = new Date().toISOString();
    // 放回待取的重新算 7 天，免得下次打开又被收走。
    const back = status === 'todo' ? { arrivedAt: now, deadline: p.deadline && p.deadline > now ? p.deadline : null } : {};
    save(parcels.map((q) => q.id === p.id ? { ...q, ...back, status, doneAt: now } : q), settings);
  };
  const remove = (p) => {
    setOpen(null);
    save(parcels.filter((q) => q.id !== p.id), settings);
  };
  const paste = (text) => {
    const r = parseSms(text || '');
    if (!r || r.kind !== 'arrived') { setHint('没认出取件码'); return; }
    setHint(null);
    save(merge(parcels, [{ id: 'p' + Date.now(), body: text, at: new Date().toISOString() }]), settings);
  };
  const change = (patch) => {
    const s = { ...settings, ...patch };
    setSettings(s);
    store.set('settings', s);
    syncNotifications(parcels, s).catch(() => {});
  };

  return (
    <Page title="取快递" actions={[{ icon: 'settings', label: '设置', onPress: () => setShowSettings(true) }]}>
      {first && (
        <Stack>
          <Box bg="accent" radius="card" pad="l" onPress={() => clipboard.write(first.code)}>
            <Stack gap="s">
              <Text role="labelMedium" tone="onAccent" text={dueLabel(first.deadline) || '待取'} />
              <Stack dir="row" align="baseline">
                <Text role="displaySmall" tone="onAccent" numeric text={first.code} />
                <Spacer />
                <Text role="bodySmall" tone="onAccent" text={first.station || ''} />
              </Stack>
            </Stack>
          </Box>
        </Stack>
      )}
      <Chips value={tab} onChange={setTab} options={[
        { value: 'todo', label: todo.length ? `待取 ${todo.length}` : '待取' },
        { value: 'done', label: '历史' },
      ]} />
      {shown.length > 0 && (
        <Section>
          {shown.map((p) => [
            <Row key={p.id} title={p.code}
              meta={[p.station, p.status === 'todo' ? dueLabel(p.deadline) : p.status === 'returned' ? '已退回' : p.status === 'stale' ? '过期' : null]
                .filter(Boolean).join('  ')}
              badge={p.status === 'todo' && p.deadline && dayDiff(new Date(p.deadline), new Date()) <= 0 ? '急' : null}
              onPress={() => setOpen(open === p.id ? null : p.id)} />,
            open === p.id && (
              <Stack key={p.id + '-act'} dir="row" gap="s" pad="m">
                {p.status === 'todo'
                  ? <Button primary flex={1} onPress={() => mark(p, 'done')}>已取</Button>
                  : <Button flex={1} onPress={() => mark(p, 'todo')}>放回待取</Button>}
                <Button flex={1} onPress={() => clipboard.write(p.code)}>复制</Button>
                <Menu items={[{ label: '删除', icon: 'delete', destructive: true, onPress: () => remove(p) }]} />
              </Stack>
            ),
          ])}
        </Section>
      )}
      {shown.length === 0 && problem === null && (
        <Message kind="empty" text={tab === 'todo' ? '没有待取的快递' : '还没有记录'} />
      )}
      {problem === 'declined' && (
        <Message kind="error" text="没有读短信的权限" detail="可以把取件短信粘贴到下面" />
      )}
      {problem === 'not_available' && <Message kind="empty" text="这台设备读不了短信" />}
      <Section>
        <Field label="粘贴短信" type="text" value="" placeholder={hint || '收到的取件短信'} onChange={paste} />
      </Section>
      {showSettings && (
        <Page title="设置" onBack={() => setShowSettings(false)}>
          <Section>
            <Toggle label="通知栏显示取件码" value={settings.pin} onChange={(v) => change({ pin: v })} />
            <Field label="到期当天提醒" type="time" value={settings.remindAt} onChange={(v) => change({ remindAt: v })} />
          </Section>
        </Page>
      )}
    </Page>
  );
}
