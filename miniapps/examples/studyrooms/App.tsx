// 研讨间：成长空间某间房的某个时段有空位时通知，点通知上的「预约」确认后预约。
// 每 15 分钟去办事大厅看一次（App 没开着也看）；选时段时有空位的可以直接预约。
import { permission,
  stored, state, resource, effect, channels, notifications, tile, every, runNow, view, s, spaces, open, back, openPage,
  errorMessage, type Room, type Slot, type CapabilityError,
} from 'rucgo';
import { Page, Section, Row, Chips, Message, Button, Stack, Text, Tile, Stat, List, Line, Loaded } from 'rucgo/ui';
import { allFree, contiguous, dayLabel, over, queries, ymd, type Watch } from './watch.ts';

// ---------------------------------------------------------------- 数据

const watches = stored<Watch[]>('watches', []);
const status = state({ error: null as string | null, checkedAt: null as Date | null, note: null as string | null });

const active = () => watches.filter((w) => w.state !== 'booked' && !over(w));
const booked = () => watches.filter((w) => w.state === 'booked' && !over(w));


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
    status.error = errorMessage(e);
  }
}

every(15, check);

/** 约下一条「盯」。App 会先弹确认。 */
async function book(w: Watch) {
  status.note = null;
  try {
    const r = await spaces.book(w.room, w.date, w.times);
    if (r.next === 'unfinished') {
      status.note = '有一项预约尚未提交申请表，请先在「我的预约」中处理。';
      return;
    }
    w.state = 'booked';
    w.needsForm = r.next === 'application';
    if (r.next === 'application') w.formId = r.id;
  } catch (e) {
    if ((e as CapabilityError).code === 'declined') return;
    status.note = errorMessage(e);
    await check();
  }
}

function remove(w: Watch) {
  watches.splice(watches.indexOf(w), 1);
}

const when = (w: Watch) => `${dayLabel(w.date)} ${w.start}–${w.end}`;

// ---------------------------------------------------------------- 通知与磁贴

channels({ free: { name: '空位提醒', kind: 'reminder' } });

notifications(() =>
  active()
    .filter((w) => w.state === 'free')
    .map((w) => ({
      id: 'free-' + w.id,
      channel: 'free',
      title: `${w.roomName} 有空位`,
      body: when(w),
      actions: [{ label: '预约', open: true, onPress: () => book(w) }],
    })),
);

tile(({ w }) => {
  const free = active().filter((x) => x.state === 'free');
  const list = [...free, ...active().filter((x) => x.state === 'waiting')];
  if (!list.length) return <Tile><Text role="bodySmall" tone="secondary" text="暂无空位提醒" /></Tile>;
  return (
    <Tile level={free.length ? 'attention' : 'calm'}>
      {w === 1 ? (
        <Stat label={free.length ? '有空位' : '空位提醒'} value={free.length || list.length} />
      ) : (
        <List items={list} more={(n) => `另有 ${n} 项`}>
          {(x) => <Line title={x.roomName} meta={when(x)} value={x.state === 'free' ? '有空位' : null} />}
        </List>
      )}
    </Tile>
  );
});

// ---------------------------------------------------------------- 对外接口

export const watching = view(
  () => active().map(({ roomName, date, start, end, state }) => ({ room: roomName, date, start, end, free: state === 'free' })),
  {
    describe: '成长空间空位提醒',
    type: s.list({ room: s.string(), date: s.string('YYYY-MM-DD'), start: s.string('HH:mm'), end: s.string('HH:mm'), free: s.boolean() }),
  },
);

// ---------------------------------------------------------------- 页面

export default function Home() {
  const mine = resource(() => spaces.mine());
  // 打开就看一眼，不等下一次定时。
  effect(() => {
    runNow();
  });
  const list = active();
  // 学校那边的预约里，已经作为「约到的」列出来的不重复列。
  const upcoming = (mine.data ?? []).filter(
    (b) =>
      b.periods.some((p) => p.date >= ymd(new Date())) &&
      !booked().some((w) => w.room === b.room && b.periods.some((p) => p.date === w.date && p.start === w.start)),
  );

  return (
    <Page title="研讨间" actions={[{ icon: 'add', label: '添加空位提醒', to: Rooms }]}
      onRefresh={() => (mine.reload(), runNow())}>
      {status.note && <Message kind="info" text={status.note} />}
      {status.error && <Message kind="error" text={status.error} actionLabel="重试" onAction={runNow} />}
      <Section title="空位提醒" empty={list.length ? undefined : '暂无空位提醒'}>
        {list.map((w) => (
          <Row key={w.id} title={w.roomName} meta={[when(w), w.building]}
            value={w.state === 'free' ? '预约' : '已满'} valueTone={w.state === 'free' ? 'positive' : 'tertiary'}
            onPress={w.state === 'free' ? () => book(w) : undefined}
            swipe={[{ label: '删除', icon: 'delete', tone: 'accent', onPress: () => remove(w) }]} />
        ))}
      </Section>
      {!list.length && (
        <Stack>
          <Button primary icon="add" to={Rooms}>添加空位提醒</Button>
        </Stack>
      )}
      <Section title="已预约">
        {booked().map((w) => (
          <Row key={w.id} title={w.roomName} meta={[when(w), w.building]} value={w.needsForm ? '待提交申请表' : undefined}
            valueTone="warning"
            onPress={w.needsForm && w.formId ? () => openPage('spaces.application', { room: w.room, id: w.formId }) : undefined}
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
  const rooms = resource(() => spaces.rooms());
  const filter = state({ kind: 'discussion' });
  const kind = filter.kind;
  return (
    <Page title="选择房间" onRefresh={rooms.reload}>
      <Chips value={kind} onChange={(v) => (filter.kind = v)} options={{ discussion: '研讨室', all: '全部' }} />
      <Loaded value={rooms}>
        {(all) => {
          const shown = all.filter((r) => kind === 'all' || r.category === DISCUSSION);
          return [...new Set(shown.map((r) => r.building))].map((b) => (
            <Section key={b} title={b}>
              {shown.filter((r) => r.building === b).map((r) => (
                <Row key={r.id} title={r.name} meta={[kind === 'all' ? r.category : null, `${r.capacity} 人`]}
                  onPress={() => open(Times, { room: r })} />
              ))}
            </Section>
          ));
        }}
      </Loaded>
    </Page>
  );
}

function Times({ room }: { room: Room }) {
  const slots = resource(() => spaces.slots(room.id, { days: 7 }));
  return (
    <Page title={room.name} onRefresh={slots.reload}>
      <Loaded value={slots}>{(list) => <Pick room={room} slots={list} reload={slots.reload} />}</Loaded>
    </Page>
  );
}

function Pick({ room, slots, reload }: { room: Room; slots: Slot[]; reload: () => void }) {
  const ui = state({ date: null as string | null, picked: [] as number[], busy: false });
  const { picked } = ui;

  const dates = [...new Set(slots.filter((s) => !over(s)).map((s) => s.date))];
  // 没选过日期时停在第一个还有时段的那天。
  const date = ui.date && dates.includes(ui.date) ? ui.date : dates[0] ?? ymd(new Date());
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
  const toggle = (t: number) => (ui.picked = picked.includes(t) ? picked.filter((x) => x !== t) : [...picked, t]);
  const pickDate = (d: string) => {
    ui.date = d;
    ui.picked = [];
  };
  const watch = async () => {
    watches.push(draft());
    // 有空位时在后台发通知，那时不能询问用户，添加时就请求授权。
    await permission('notify').request();
    back();
    back();
  };
  const bookNow = async () => {
    const w = draft();
    watches.push(w);
    ui.busy = true;
    await book(w);
    ui.busy = false;
    if (w.state === 'booked') {
      back();
      back();
    } else {
      // 没约成（取消了，或刚被人约走）：不留这条，重新读时段。
      remove(w);
      ui.picked = [];
      reload();
    }
  };
  const label = (s: Slot) => (s.free ? '可预约' : s.opensOn ? `${dayLabel(s.opensOn)}开放` : '已满');

  return (
    <>
      <Chips value={date} onChange={pickDate} options={dates.map((d) => ({ value: d, label: dayLabel(d) }))} />
      <Section empty="当天暂无可选时段">
        {day.map((s) => (
          <Row key={s.time} title={`${s.start}–${s.end}`} value={label(s)} valueTone={s.free ? 'positive' : 'tertiary'}
            selected={picked.includes(s.time)} onPress={() => toggle(s.time)} />
        ))}
      </Section>
      {chosen.length > 0 && !ok && <Message kind="info" text="请选择连续的时段" />}
      {ok && (
        <Stack gap="s">
          {free ? (
            <Button primary busy={ui.busy} onPress={bookNow}>预约</Button>
          ) : (
            <Button primary onPress={watch}>有空位时提醒</Button>
          )}
        </Stack>
      )}
    </>
  );
}
