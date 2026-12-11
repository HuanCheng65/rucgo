// 研讨间：盯成长空间某间房的某个时段，空出来就通知，点通知上的「约下」确认后直接约。
// 每 15 分钟去办事大厅看一眼（App 没开着也看）；能约的时段在选的时候就能直接约。
import {
  persisted, shared, channels, notifications, tile, every, runNow, view, action, s, spaces, open, back,
  useState, useEffect, type Room, type Slot, type MyBooking, type CapabilityError,
} from 'rucgo';
import { Page, Section, Row, Chips, Message, Button, Stack, Text, Tile, Stat, List, Line } from 'rucgo/ui';
import { allFree, contiguous, dayLabel, over, queries, ymd, type Watch } from './watch.ts';

// ---------------------------------------------------------------- 数据

const watches = persisted<Watch[]>('watches', []);
const status = shared({ error: null as string | null, checkedAt: null as Date | null, note: null as string | null });

const active = () => watches.filter((w) => w.state !== 'booked' && !over(w));
const booked = () => watches.filter((w) => w.state === 'booked' && !over(w));

const errorText = (e: unknown) => {
  const code = (e as CapabilityError)?.code;
  if (code === 'not_signed_in') return '登录过期了，打开 RUCGo 重新登录';
  return (e as Error)?.message || '办事大厅没有回应';
};

/** 去办事大厅看一眼盯着的时段。过了的顺手清掉。 */
async function check() {
  for (const w of watches.filter((w) => over(w))) watches.splice(watches.indexOf(w), 1);
  const list = active();
  if (!list.length) return;
  try {
    for (const q of queries(list)) {
      const slots = await spaces.slots(q.room, { from: q.from, days: q.days });
      for (const w of list) if (w.room === q.room) w.state = allFree(w, slots) ? 'free' : 'waiting';
    }
    status.error = null;
    status.checkedAt = new Date();
  } catch (e) {
    status.error = errorText(e);
  }
}

every(15, check);

/** 约下一条「盯」。App 会先弹确认。 */
async function book(w: Watch) {
  status.note = null;
  try {
    const r = await spaces.book(w.room, w.date, w.times);
    if (r.next === 'unfinished') {
      status.note = '有一条预约还没交申请表，先去 RUCGo 的我的预约里处理';
      return;
    }
    w.state = 'booked';
    w.needsForm = r.next === 'application';
  } catch (e) {
    if ((e as CapabilityError).code === 'declined') return;
    status.note = errorText(e);
    await check();
  }
}

function remove(w: Watch) {
  watches.splice(watches.indexOf(w), 1);
}

const when = (w: Watch) => `${dayLabel(w.date)} ${w.start}–${w.end}`;

// ---------------------------------------------------------------- 通知与磁贴

channels({ free: { name: '空出来了', kind: 'reminder' } });

notifications(() =>
  active()
    .filter((w) => w.state === 'free')
    .map((w) => ({
      id: 'free-' + w.id,
      channel: 'free',
      title: `${w.roomName} 空出来了`,
      body: when(w),
      actions: [{ label: '约下', open: true, onPress: () => book(w) }],
    })),
);

tile(({ w }) => {
  const free = active().filter((x) => x.state === 'free');
  const list = [...free, ...active().filter((x) => x.state === 'waiting')];
  if (!list.length) return <Tile><Text role="bodySmall" tone="secondary" text="没有盯着的时段" /></Tile>;
  return (
    <Tile level={free.length ? 'attention' : 'calm'}>
      {w === 1 ? (
        <Stat label={free.length ? '空出来了' : '盯着'} value={free.length || list.length} />
      ) : (
        <List items={list} more={(n) => `还有 ${n} 个`}>
          {(x) => <Line title={x.roomName} meta={when(x)} value={x.state === 'free' ? '空了' : null} />}
        </List>
      )}
    </Tile>
  );
});

// ---------------------------------------------------------------- 对外接口

export const watching = view(
  () => active().map(({ roomName, date, start, end, state }) => ({ room: roomName, date, start, end, free: state === 'free' })),
  {
    describe: '盯着的成长空间时段',
    type: s.list({ room: s.string(), date: s.string('YYYY-MM-DD'), start: s.string('HH:mm'), end: s.string('HH:mm'), free: s.boolean() }),
  },
);

// ---------------------------------------------------------------- 页面

export default function Home() {
  const [mine, setMine] = useState<MyBooking[] | null>(null);
  // 打开就看一眼，不等下一次定时。
  useEffect(() => {
    runNow();
    spaces.mine().then(setMine, () => setMine([]));
  }, []);
  const list = active();
  // 学校那边的预约里，已经作为「约到的」列出来的不重复列。
  const upcoming = (mine ?? []).filter(
    (b) =>
      b.periods.some((p) => p.date >= ymd(new Date())) &&
      !booked().some((w) => w.room === b.room && b.periods.some((p) => p.date === w.date && p.start === w.start)),
  );

  return (
    <Page title="研讨间" actions={[{ icon: 'add', label: '盯一个时段', to: Rooms }]}>
      {status.note && <Message kind="info" text={status.note} />}
      {status.error && <Message kind="error" text={status.error} actionLabel="重试" onAction={runNow} />}
      <Section title="盯着的时段" empty={list.length ? undefined : '还没有盯着的时段'}>
        {list.map((w) => (
          <Row key={w.id} title={w.roomName} meta={[when(w), w.building]}
            value={w.state === 'free' ? '约下' : '没空'} valueTone={w.state === 'free' ? 'positive' : 'tertiary'}
            onPress={w.state === 'free' ? () => book(w) : undefined}
            swipe={[{ label: '不盯了', icon: 'delete', tone: 'accent', onPress: () => remove(w) }]} />
        ))}
      </Section>
      {!list.length && (
        <Stack>
          <Button primary icon="add" to={Rooms}>盯一个时段</Button>
        </Stack>
      )}
      <Section title="约到的">
        {booked().map((w) => (
          <Row key={w.id} title={w.roomName} meta={[when(w), w.building]} value={w.needsForm ? '待交表' : '已约'}
            valueTone={w.needsForm ? 'warning' : 'positive'}
            swipe={[{ label: '移除', tone: 'secondary', onPress: () => remove(w) }]} />
        ))}
        {upcoming.map((b) => (
          <Row key={'m' + b.id} title={b.name} meta={b.text} value={b.status} />
        ))}
      </Section>
    </Page>
  );
}

const DISCUSSION = '小型研讨室';

function Rooms() {
  const [rooms, setRooms] = useState<Room[] | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [kind, setKind] = useState('discussion');
  useEffect(() => {
    spaces.rooms().then(setRooms, (e) => setError(errorText(e)));
  }, []);
  if (error) return <Page title="选房间"><Message kind="error" text={error} /></Page>;
  if (!rooms) return <Page title="选房间"><Message kind="empty" text="正在读取" /></Page>;

  const shown = rooms.filter((r) => kind === 'all' || r.category === DISCUSSION);
  const buildings = [...new Set(shown.map((r) => r.building))];
  return (
    <Page title="选房间">
      <Chips value={kind} onChange={setKind} options={{ discussion: '研讨室', all: '全部' }} />
      {buildings.map((b) => (
        <Section key={b} title={b}>
          {shown.filter((r) => r.building === b).map((r) => (
            <Row key={r.id} title={r.name} meta={[kind === 'all' ? r.category : null, `${r.capacity} 人`]}
              onPress={() => open(Times, { room: r })} />
          ))}
        </Section>
      ))}
    </Page>
  );
}

function Times({ room }: { room: Room }) {
  const [slots, setSlots] = useState<Slot[] | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [pickedDate, setDate] = useState<string | null>(null);
  const [picked, setPicked] = useState<number[]>([]);
  const [busy, setBusy] = useState(false);
  const load = () => spaces.slots(room.id, { days: 7 }).then(setSlots, (e) => setError(errorText(e)));
  useEffect(() => {
    load();
  }, []);
  if (error) return <Page title={room.name}><Message kind="error" text={error} /></Page>;
  if (!slots) return <Page title={room.name}><Message kind="empty" text="正在读取" /></Page>;

  const dates = [...new Set(slots.filter((s) => !over(s)).map((s) => s.date))];
  // 没选过日期时停在第一个还有时段的那天。
  const date = pickedDate && dates.includes(pickedDate) ? pickedDate : dates[0] ?? ymd(new Date());
  const day = slots.filter((s) => s.date === date && !over(s));
  const chosen = day.filter((s) => picked.includes(s.time));
  const ok = chosen.length > 0 && contiguous(chosen, day);
  const free = ok && chosen.every((s) => s.free);
  const draft = (): Watch => ({
    id: `${room.id}-${date}-${chosen[0].time}-${Date.now()}`,
    room: room.id,
    roomName: room.name,
    building: room.building,
    date,
    times: chosen.map((s) => s.time),
    start: chosen[0].start,
    end: chosen[chosen.length - 1].end,
    state: free ? 'free' : 'waiting',
  });
  const toggle = (t: number) => setPicked((p) => (p.includes(t) ? p.filter((x) => x !== t) : [...p, t]));
  const pickDate = (d: string) => {
    setDate(d);
    setPicked([]);
  };
  const watch = () => {
    watches.push(draft());
    back();
    back();
  };
  const bookNow = async () => {
    const w = draft();
    watches.push(w);
    setBusy(true);
    await book(w);
    setBusy(false);
    if (w.state === 'booked') {
      back();
      back();
    } else {
      // 没约成（取消了，或刚被人约走）：不留这条，重新读时段。
      remove(w);
      setPicked([]);
      load();
    }
  };
  const label = (s: Slot) => (s.free ? '可约' : s.opensOn ? `${dayLabel(s.opensOn)}开放` : '已满');

  return (
    <Page title={room.name}>
      <Chips value={date} onChange={pickDate} options={dates.map((d) => ({ value: d, label: dayLabel(d) }))} />
      <Section empty="这天没有能选的时段">
        {day.map((s) => (
          <Row key={s.time} title={`${s.start}–${s.end}`} value={label(s)} valueTone={s.free ? 'positive' : 'tertiary'}
            selected={picked.includes(s.time)} onPress={() => toggle(s.time)} />
        ))}
      </Section>
      {chosen.length > 0 && !ok && <Message kind="info" text="选连着的时段" />}
      {ok && (
        <Stack gap="s">
          {free ? (
            <Button primary busy={busy} onPress={bookNow}>约下</Button>
          ) : (
            <Button primary onPress={watch}>空出来时提醒我</Button>
          )}
        </Stack>
      )}
    </Page>
  );
}
