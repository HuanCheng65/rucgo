// 取快递：读取件短信，取件码放在通知栏，到期当天提醒。
// 取完一般不会再来短信，所以「已取」靠人点（通知上就有按钮）；忘了点的，过截止一天、
// 或没写截止放了 7 天，算进历史。
import { useState, useStored, useInbox, Notification, Reminder, clipboard, days, by } from 'rucgo';
import { Page, Section, Row, Chips, Button, Message, Toggle, Field, Box, Text, Menu } from 'rucgo/ui';
import { parseSms, KEYWORDS } from './parse.js';

export default function App() {
  const [parcels, setParcels] = useStored('parcels', []);
  const [settings, setSettings] = useStored('settings', { pin: true, remindAt: '18:00' });
  const [tab, setTab] = useState('todo');
  const [open, setOpen] = useState(null);
  const [showSettings, setShowSettings] = useState(false);
  const [hint, setHint] = useState(null);

  const add = (r, id) => {
    if (r?.kind === 'arrived')
      setParcels((ps) => (ps.some((p) => p.id === id || (p.status === 'todo' && p.code === r.code)) ? ps
        : [...ps, { ...r, id, arrivedAt: new Date(), status: 'todo' }]));
    if (r?.kind === 'picked' || r?.kind === 'returned')
      setParcels((ps) => ps.map((p) => (p.status === 'todo' && p.code === r.code ? { ...p, status: 'done', doneAt: new Date() } : p)));
    return r;
  };
  const inbox = useInbox({ contains: KEYWORDS, days: 14 }, (sms) => add(parseSms(sms.body, sms.at), 'sms' + sms.id));

  const mark = (p, status) => {
    setOpen(null);
    // 放回待取的从现在重新算，免得马上又算进历史。
    const back = status === 'todo' ? { arrivedAt: new Date(), deadline: p.deadline > new Date() ? p.deadline : null } : {};
    setParcels((ps) => ps.map((q) => (q.id === p.id ? { ...q, ...back, status, doneAt: new Date() } : q)));
  };
  const remove = (p) => setParcels((ps) => ps.filter((q) => q.id !== p.id));
  const paste = (text) => setHint(add(parseSms(text), `p${Date.now()}`)?.kind === 'arrived' ? null : '没认出取件码');

  // 到期那天的提醒时间；截止比它早就提前两小时。
  const remindAt = (due) => {
    const at = days.at(due, settings.remindAt);
    return at < due ? at : new Date(due - 2 * 3600e3);
  };
  const stale = (p) => (p.deadline ? days.since(p.deadline) > 1 : days.since(p.arrivedAt) > 7);
  const todo = parcels.filter((p) => p.status === 'todo' && !stale(p)).sort(by((p) => p.deadline));
  const history = parcels.filter((p) => !todo.includes(p)).sort(by((p) => -(p.doneAt ?? p.arrivedAt))).slice(0, 30);
  const [first] = todo;

  return (
    <Page title="取快递" actions={[{ icon: 'settings', label: '设置', onPress: () => setShowSettings(true) }]}>
      {settings.pin && first && (
        <Notification id="codes" pinned title={todo.length === 1 ? first.code : `${todo.length} 件待取`}
          body={todo.map((p) => [p.code, p.station].filter(Boolean).join('  ')).join('\n')}
          actions={[{ label: todo.length === 1 ? '已取' : '都取了', onPress: () => todo.forEach((p) => mark(p, 'done')) }]} />
      )}
      {todo.filter((p) => p.deadline).map((p) => (
        <Reminder key={'due-' + p.id} at={remindAt(p.deadline)}
          title={`${p.code} ${days.due(p.deadline)}取`} body={p.station}
          actions={[{ label: '已取', onPress: () => mark(p, 'done') }]} />
      ))}

      {first && (
        <Box bg="accent" radius="card" pad="l" onPress={() => clipboard.write(first.code)}>
          <Text role="labelMedium" text={days.due(first.deadline) ?? '待取'} />
          <Text role="displaySmall" numeric text={first.code} />
          <Text role="bodySmall" text={first.station} />
        </Box>
      )}
      <Chips value={tab} onChange={setTab} options={{ todo: todo.length ? `待取 ${todo.length}` : '待取', history: '历史' }} />
      <Section empty={tab === 'todo' ? '没有待取的快递' : '还没有记录'}>
        {(tab === 'todo' ? todo : history).map((p) => (
          <Row key={p.id} title={p.code} meta={[p.station, p.status === 'todo' ? days.due(p.deadline) : null]}
            onPress={() => setOpen(open === p.id ? null : p.id)} expanded={open === p.id}>
            {p.status === 'todo'
              ? <Button primary onPress={() => mark(p, 'done')}>已取</Button>
              : <Button onPress={() => mark(p, 'todo')}>放回待取</Button>}
            <Button onPress={() => clipboard.write(p.code)}>复制</Button>
            <Menu items={[{ label: '删除', icon: 'delete', destructive: true, onPress: () => remove(p) }]} />
          </Row>
        ))}
      </Section>
      {inbox.error === 'declined' && <Message kind="error" text="没有读短信的权限" detail="可以把取件短信粘贴到下面" />}
      {inbox.error === 'not_available' && <Message kind="empty" text="这台设备读不了短信" />}
      <Section>
        <Field label="粘贴短信" type="text" placeholder={hint ?? '收到的取件短信'} onSubmit={paste} />
      </Section>

      {showSettings && (
        <Page title="设置" onBack={() => setShowSettings(false)}>
          <Section>
            <Toggle label="通知栏显示取件码" value={settings.pin} onChange={(pin) => setSettings({ pin })} />
            <Field label="到期当天提醒" type="time" value={settings.remindAt} onChange={(remindAt) => setSettings({ remindAt })} />
          </Section>
        </Page>
      )}
    </Page>
  );
}
