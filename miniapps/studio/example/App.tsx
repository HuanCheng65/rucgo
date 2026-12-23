// 电费提醒：显示宿舍剩余电量，低于设定值时通知。
import { stored, state, resource, channels, notifications, tile, every, card, permission, errorMessage } from 'rucgo';
import { Page, Section, Row, Field, Toggle, Stat, Text, Tile, Loaded } from 'rucgo/ui';

// 存在本机的数据：直接改，界面和通知自动跟着变。改名会丢数据，key 定了就别动。
const settings = stored('settings', { remind: false, below: 20 });
// 不存盘的状态：写法一样，只是关掉应用就没了。
const last = state({ kwh: null as number | null, error: null as string | null });

async function check() {
  try {
    last.kwh = (await card.dorm()).kwh;
    last.error = null;
  } catch (e) {
    last.error = errorMessage(e);
  }
}

// App 没开着也会跑（最短 15 分钟，夜里不跑）。
every(60, check);

channels({ low: { name: '电量不足', kind: 'reminder' } });

// 通知是从数据算出来的：此刻该有哪些就返回哪些，不用自己发和撤。
notifications(() =>
  settings.remind && last.kwh != null && last.kwh < settings.below
    ? [{ id: 'low', channel: 'low', title: `剩余电量 ${last.kwh} kWh`, body: '低于提醒值，请及时充值。' }]
    : [],
);

tile(({ w }) => (
  <Tile level={last.kwh != null && last.kwh < settings.below ? 'attention' : 'calm'}>
    {last.kwh == null ? (
      <Text role="bodySmall" tone="secondary" text="暂无数据" />
    ) : (
      <Stat label={w === 1 ? '电量' : '宿舍剩余电量'} value={last.kwh} unit="kWh" />
    )}
  </Tile>
));

// 通知第一次多半在后台发，那时不能询问用户：打开提醒时就请求授权，不允许就不打开。
async function setRemind(on: boolean) {
  settings.remind = on && (await permission('notify').request()) === 'granted';
}

export default function Home() {
  const dorm = resource(() => card.dorm());
  return (
    <Page title="电费提醒" onRefresh={dorm.reload}>
      <Loaded value={dorm}>
        {(d) => (
          <Section>
            <Row title={[d.building, d.room].filter(Boolean).join(' ') || '宿舍'} value={d.kwh == null ? '暂无数据' : `${d.kwh} kWh`} />
          </Section>
        )}
      </Loaded>
      <Section title="提醒">
        <Toggle label="电量低时提醒" value={settings.remind} onChange={setRemind} />
        {settings.remind && (
          <Field label="低于此值时提醒" type="number" unit="kWh" value={settings.below}
            onChange={(v) => { if (v != null) settings.below = v; }} />
        )}
      </Section>
    </Page>
  );
}
