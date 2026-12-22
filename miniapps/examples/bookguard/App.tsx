// 预约冲突提醒：约空间之前先看这段时间有没有课和日程，冲突时说明是哪一项，由用户决定要不要
// 继续。从空间预约页、Remi、别的应用发起的都会经过。示例应用，用来试拦操作（before 拦预约）。
import { stored, before, after, stop, calendar } from 'rucgo';
import { Page, Section, Row, Toggle, Message } from 'rucgo/ui';

const settings = stored('settings', { on: true });
/** 装上以后约过的，最近的在前。 */
const booked = stored<{ place: string; when: string }[]>('booked', []);

before('action.space.book@1', async (book) => {
  if (!settings.on) return;
  for (const p of book.periods) {
    const events = await calendar.events({ from: p.date, days: 1 });
    // 时刻都是同一天的本地时间，写法等长，直接比文字。
    const clash = events.find((e) => !e.allDay && e.start.slice(11, 16) < p.end && e.end.slice(11, 16) > p.start);
    if (clash) stop(`${p.start}-${p.end} 与「${clash.title}」时间冲突`, { canContinue: true });
  }
});

after('action.space.book@1', (result, book) => {
  if (result.next === 'unfinished') return;
  booked.unshift({ place: book.place, when: book.periods.map((p) => `${p.date} ${p.start}-${p.end}`).join('、') });
  booked.splice(20);
});

export default function Home() {
  return (
    <Page title="预约冲突提醒">
      <Section>
        <Toggle label="预约前核对日程" value={settings.on} onChange={(v) => (settings.on = v)} />
      </Section>
      {booked.length === 0 ? (
        <Message kind="empty" text="暂无预约" />
      ) : (
        <Section title="最近的预约">
          {booked.map((b) => (
            <Row key={b.when + b.place} title={b.place} meta={[b.when]} />
          ))}
        </Section>
      )}
    </Page>
  );
}
