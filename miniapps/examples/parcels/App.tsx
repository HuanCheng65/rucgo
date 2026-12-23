// 取快递：读取件短信，新到的发一条通知，到期当天提醒。
// 取完一般不会再来短信，所以「已取」靠人点（通知上就有按钮）；忘了点的，过截止一天、
// 或没写截止放了 7 天，算进历史。
import { stored, state, effect, sms, permission, channels, notifications, tile, view, action, s, clipboard, days, by } from 'rucgo';
import { Page, Section, Row, Chips, Message, Field, Box, Stack, Text, Tile, Stat, List, Line } from 'rucgo/ui';
import { parseSms, KEYWORDS, type Parsed } from './parse.ts';

// ---------------------------------------------------------------- 数据

interface Parcel {
  id: string;
  code: string;
  station: string | null;
  carrier: string | null;
  deadline: Date | null;
  arrivedAt: Date;
  status: 'todo' | 'done';
  doneAt?: Date;
}

const parcels = stored<Parcel[]>('parcels', []);
const settings = stored('settings', { remindAt: '18:00' });

const stale = (p: Parcel) => (p.deadline ? days.since(p.deadline) > 1 : days.since(p.arrivedAt) > 7);
const pending = () => parcels.filter((p) => p.status === 'todo' && !stale(p)).sort(by((p) => p.deadline));
const history = () => parcels.filter((p) => !pending().includes(p)).sort(by((p) => -(p.doneAt ?? p.arrivedAt)));

function add(r: Parsed | null, id: string) {
  if (r?.kind === 'arrived') {
    if (parcels.some((p) => p.id === id || (p.status === 'todo' && p.code === r.code))) return;
    parcels.push({ ...r, id, arrivedAt: new Date(), status: 'todo' });
  } else if (r?.kind === 'picked') {
    parcels.filter((p) => p.status === 'todo' && p.code === r.code).forEach(pick);
  }
}

function pick(p: Parcel) {
  p.status = 'done';
  p.doneAt = new Date();
}

function putBack(p: Parcel) {
  p.status = 'todo';
  p.arrivedAt = new Date();
}

function remove(p: Parcel) {
  parcels.splice(parcels.indexOf(p), 1);
}

// 到期那天的提醒时间；截止比它早就提前两小时。
function remindAt(due: Date) {
  const at = days.at(due, settings.remindAt);
  return at < due ? at : new Date(+due - 2 * 3600e3);
}

// ---------------------------------------------------------------- 短信与通知

sms.on({ contains: KEYWORDS }, (msg) => add(parseSms(msg.body, msg.at), 'sms' + msg.id));

channels({
  arrived: { name: '新到快递', kind: 'update' },
  due: { name: '截止提醒', kind: 'reminder' },
});

const where = (p: Parcel) => [p.station, days.due(p.deadline)].filter(Boolean).join('，');

notifications(() =>
  pending().flatMap((p) => [
    {
      id: 'new-' + p.id,
      channel: 'arrived',
      title: p.code,
      body: where(p),
      actions: [
        { label: '已取', onPress: () => pick(p) },
        { label: '复制', onPress: () => clipboard.write(p.code) },
      ],
    },
    p.deadline && {
      id: 'due-' + p.id,
      channel: 'due',
      at: remindAt(p.deadline),
      title: p.code,
      body: where(p),
      actions: [{ label: '已取', onPress: () => pick(p) }],
    },
  ]),
);

// ---------------------------------------------------------------- 磁贴

const dueToday = (p: Parcel) => !!p.deadline && days.from(p.deadline) <= 0;

tile(({ w, h }) => {
  const [first, ...rest] = pending();
  if (!first) return <Tile><Text role="bodySmall" tone="secondary" text="暂无待取快递" /></Tile>;
  return (
    <Tile level={dueToday(first) ? 'attention' : 'calm'}>
      {w === 1 ? (
        <Stat label="待取" value={pending().length} />
      ) : (
        <Stack dir={w >= 4 ? 'row' : 'column'} gap="m">
          <Stack flex={1}>
            <Text role="labelMedium" text={days.due(first.deadline) ?? '待取'} />
            <Text role="displaySmall" numeric fit text={first.code} />
            <Text role="bodySmall" tone="secondary" text={first.station} />
          </Stack>
          {h >= 2 && (
            <List items={rest} flex={1} more={(n) => `另有 ${n} 件`}>
              {(p) => <Line title={p.code} meta={p.station} />}
            </List>
          )}
        </Stack>
      )}
    </Tile>
  );
});

// ---------------------------------------------------------------- 对外接口

// 只有 view / action 包过的才公开：别的应用 import { waiting, pick } from 'app:parcels'。
export const waiting = view(
  () => pending().map(({ code, station, deadline }) => ({ code, station, deadline })),
  {
    describe: '待取快递',
    type: s.list({ code: s.string(), station: s.string().optional(), deadline: s.date().optional() }),
  },
);

export const markPicked = action({ describe: '将快递标为已取', input: s.string('取件码') }, (code) => {
  const hit = parcels.filter((p) => p.status === 'todo' && p.code === code);
  if (!hit.length) throw new Error(`没有取件码为 ${code} 的待取快递`);
  hit.forEach(pick);
});

// ---------------------------------------------------------------- 页面

export default function Home() {
  const ui = state({ tab: 'todo', copied: null as string | null, hint: null as string | null });
  const todo = pending();
  const [first, ...rest] = todo;
  // 新快递的通知在后台发，那时不能询问用户：允许读取短信后就请求。
  const { status } = permission('sms');
  effect(() => {
    if (status === 'granted') void permission('notify').request();
  });

  const paste = (text: string) => {
    const r = parseSms(text);
    ui.hint = r?.kind === 'arrived' ? null : '未识别到取件码';
    add(r, `p${Date.now()}`);
  };
  const copy = (code: string) => {
    clipboard.write(code);
    ui.copied = code;
  };
  // 今天截止的用提醒色。
  const dueTone = (p: Parcel) => (p.deadline && days.from(p.deadline) <= 0 ? 'warning' : 'tertiary');

  return (
    <Page title="取快递" actions={[{ icon: 'settings', label: '设置', to: Settings }]}>
      {first && (
        <Box bg="accent" radius="card" pad="l" onPress={() => copy(first.code)}>
          <Stack dir="row" justify="between">
            <Text role="labelMedium" text={days.due(first.deadline) ?? '待取'} />
            <Text role="labelMedium" text={ui.copied === first.code ? '已复制' : null} />
          </Stack>
          <Text role="displaySmall" numeric text={first.code} />
          <Text role="bodySmall" text={first.station} />
        </Box>
      )}
      <Chips value={ui.tab} onChange={(v) => (ui.tab = v)}
        options={{ todo: todo.length ? `待取 ${todo.length}` : '待取', history: '历史' }} />
      {ui.tab === 'todo' ? (
        <Section empty={first ? undefined : '暂无待取快递'}>
          {rest.map((p) => (
            <Row key={p.id} title={p.code} meta={p.station} value={days.due(p.deadline) ?? undefined}
              valueTone={dueTone(p)} onPress={() => copy(p.code)}
              swipe={[{ label: '已取', icon: 'check', tone: 'positive', onPress: () => pick(p) }]} />
          ))}
        </Section>
      ) : (
        <Section empty="暂无记录">
          {history().slice(0, 30).map((p) => (
            <Row key={p.id} title={p.code} meta={[p.station, p.status === 'done' ? '已取' : '未标记已取']}
              onPress={() => copy(p.code)}
              swipe={[
                { label: '移回待取', tone: 'secondary', onPress: () => putBack(p) },
                { label: '删除', icon: 'delete', tone: 'accent', onPress: () => remove(p) },
              ]} />
          ))}
        </Section>
      )}
      {permission('sms').status === 'denied' && (
        <Message kind="info" text="未允许读取短信" detail="可将取件短信粘贴到下方。"
          actionLabel="允许" onAction={() => void permission('sms').request()} />
      )}
      {sms.error === 'declined' && <Message kind="error" text="未获得短信权限" detail="可将取件短信粘贴到下方。" />}
      {sms.error === 'not_available' && <Message kind="empty" text="此设备不支持读取短信" />}
      <Section>
        <Field label="粘贴短信" type="text" placeholder={ui.hint ?? '取件短信'} onSubmit={paste} />
      </Section>
    </Page>
  );
}

function Settings() {
  return (
    <Page title="设置">
      <Section>
        <Field label="截止当天提醒时间" type="time" value={settings.remindAt} onChange={(v) => (settings.remindAt = v)} />
      </Section>
    </Page>
  );
}
