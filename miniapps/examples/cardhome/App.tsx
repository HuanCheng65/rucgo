// 餐费预算：整页换掉 App 的校园卡页，先看本月还能花多少。示例应用，用来试接管整页
// （wrap 一个 page.*）：自己的状态、调能力、压下一页，和它自己的页面共用一份数据。
import { stored, state, resource, wrap, card, open, back } from 'rucgo';
import { Page, Section, Row, Field, Button, Loaded, Toggle, Stat, Segmented } from 'rucgo/ui';

const settings = stored('settings', { budget: 1500, original: false });

const yuan = (fen: number) => `¥${(fen / 100).toFixed(2)}`;

function CardHome({ Original }: { Original: (props: {}) => JSX.Element }) {
  const view = state({ kind: 'left' });
  const data = resource(async () => ({ account: await card.account(), trades: await card.trades() }));
  if (settings.original) return <Original />;
  return (
    <Page title="校园卡" actions={[{ icon: 'settings', label: '预算', onPress: () => open(Budget) }]}>
      <Segmented
        value={view.kind}
        options={[{ value: 'left', label: '本月剩余' }, { value: 'spent', label: '本月已用' }]}
        onChange={(v) => (view.kind = v)}
      />
      <Loaded value={data}>
        {({ account, trades }) => {
          const spent = trades.reduce((sum, t) => sum - Math.min(0, t.amount), 0);
          return (
            <>
              <Stat value={yuan(view.kind === 'left' ? settings.budget * 100 - spent : spent)} />
              <Section>
                <Row title="余额" value={yuan(account.balance)} />
              </Section>
              <Section title="本月流水">
                {trades.map((t, i) => (
                  <Row key={i} title={t.merchant} value={yuan(t.amount)} />
                ))}
              </Section>
            </>
          );
        }}
      </Loaded>
    </Page>
  );
}

wrap('page.card@1', (_, Original) => <CardHome Original={Original} />);

function Budget() {
  const form = state({ budget: settings.budget as number | null });
  const save = () => {
    settings.budget = form.budget ?? 0;
    back();
  };
  return (
    <Page title="预算">
      <Section>
        <Field label="每月" type="number" value={form.budget} onChange={(v) => (form.budget = v)} />
      </Section>
      <Button primary onPress={save}>保存</Button>
    </Page>
  );
}

export default function Home() {
  return (
    <Page title="餐费预算">
      <Section>
        <Toggle label="使用原校园卡页" value={settings.original} onChange={(v) => (settings.original = v)} />
      </Section>
      <Section>
        <Row title="预算" value={`¥${settings.budget}`} onPress={() => open(Budget)} />
      </Section>
    </Page>
  );
}
