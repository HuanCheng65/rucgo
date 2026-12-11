// 取快递：读取件短信，取件码放在通知栏，到期当天提醒。
// 取完一般不会再来短信，所以「已取」靠人点（通知上就有按钮）；忘了点的，过截止一天、
// 或没写截止放了 7 天，算进历史。
import { persisted, sms, notifications, clipboard, days, by, useState } from 'rucgo';
import { Page, Section, Row, Chips, Button, Message, Toggle, Field, Box, Text, Menu } from 'rucgo/ui';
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

const parcels = persisted<Parcel[]>('parcels', []);
const settings = persisted('settings', { pin: true, remindAt: '18:00' });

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

notifications(() => {
  const list = pending();
  const [first] = list;
  return [
    settings.pin && first && {
      id: 'codes',
      pinned: true,
      title: list.length === 1 ? first.code : `${list.length} 件待取`,
      body: list.map((p) => [p.code, p.station].filter(Boolean).join('  ')).join('\n'),
      actions: [{ label: list.length === 1 ? '已取' : '都取了', onPress: () => list.forEach(pick) }],
    },
    ...list.filter((p) => p.deadline).map((p) => ({
      id: 'due-' + p.id,
      at: remindAt(p.deadline!),
      title: `${p.code} ${days.due(p.deadline)}取`,
      body: p.station ?? '',
      actions: [{ label: '已取', onPress: () => pick(p) }],
    })),
  ];
});

// ---------------------------------------------------------------- 页面

export default function Home() {
  const [tab, setTab] = useState('todo');
  const [open, setOpen] = useState<string | null>(null);
  const [hint, setHint] = useState<string | null>(null);
  const [first] = pending();

  const paste = (text: string) => {
    const r = parseSms(text);
    setHint(r?.kind === 'arrived' ? null : '没认出取件码');
    add(r, `p${Date.now()}`);
  };

  return (
    <Page title="取快递" actions={[{ icon: 'settings', label: '设置', to: Settings }]}>
      {first && (
        <Box bg="accent" radius="card" pad="l" onPress={() => clipboard.write(first.code)}>
          <Text role="labelMedium" text={days.due(first.deadline) ?? '待取'} />
          <Text role="displaySmall" numeric text={first.code} />
          <Text role="bodySmall" text={first.station} />
        </Box>
      )}
      <Chips value={tab} onChange={setTab}
        options={{ todo: pending().length ? `待取 ${pending().length}` : '待取', history: '历史' }} />
      <Section empty={tab === 'todo' ? '没有待取的快递' : '还没有记录'}>
        {(tab === 'todo' ? pending() : history().slice(0, 30)).map((p) => (
          <Row key={p.id} title={p.code} meta={[p.station, p.status === 'todo' && days.due(p.deadline)]}
            onPress={() => setOpen(open === p.id ? null : p.id)} expanded={open === p.id}>
            {p.status === 'todo'
              ? <Button primary onPress={() => pick(p)}>已取</Button>
              : <Button onPress={() => putBack(p)}>放回待取</Button>}
            <Button onPress={() => clipboard.write(p.code)}>复制</Button>
            <Menu items={[{ label: '删除', icon: 'delete', destructive: true, onPress: () => remove(p) }]} />
          </Row>
        ))}
      </Section>
      {sms.error === 'declined' && <Message kind="error" text="没有读短信的权限" detail="可以把取件短信粘贴到下面" />}
      {sms.error === 'not_available' && <Message kind="empty" text="这台设备读不了短信" />}
      <Section>
        <Field label="粘贴短信" type="text" placeholder={hint ?? '收到的取件短信'} onSubmit={paste} />
      </Section>
    </Page>
  );
}

function Settings() {
  return (
    <Page title="设置">
      <Section>
        <Toggle label="通知栏显示取件码" value={settings.pin} onChange={(v) => (settings.pin = v)} />
        <Field label="到期当天提醒" type="time" value={settings.remindAt} onChange={(v) => (settings.remindAt = v)} />
      </Section>
    </Page>
  );
}
