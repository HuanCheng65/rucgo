// 常去的地方：代替 Remi 保存常用地点的工具，换成带备注的一份。示例应用，用来试代替一件工具、给 Remi 做法说明、
// 在回答里显示自己的卡片。
import { stored, state, action, view, skill, replace, open, back, toast, s } from 'rucgo';
import { Page, Section, Row, Field, Text } from 'rucgo/ui';

replace('remi.tools.place_save');

interface Haunt {
  name: string;
  where: string;
  note: string;
}

const haunts = stored<Haunt[]>('haunts', []);

const shape = { name: s.string('怎么叫它，如「自习的地方」'), where: s.string('在哪，写到楼和房间'), note: s.string('备注') };

function put(place: Haunt) {
  const i = haunts.findIndex((h) => h.name === place.name);
  if (i < 0) haunts.push(place);
  else haunts[i] = place;
}

const Line = ({ place }: { place: Haunt }) => (
  <Row title={place.name} meta={[place.where, place.note].filter(Boolean).join('，')} onPress={() => open(Edit, { name: place.name })} />
);

export const save = action(
  {
    describe: '保存用户常去的地方。用户说某处是他的宿舍、实验室或常去的地方时使用；名字相同的会改写。',
    input: s.object(shape),
    output: s.object(shape),
    always: true,
    card: (place) => <Line place={place} />,
  },
  (place) => {
    put(place);
    return place;
  },
);

export const places = view(() => [...haunts], {
  describe: '用户常去的地方，带备注',
  type: s.list(shape),
  card: (list) => (list.length ? <>{list.map((p) => <Line place={p} />)}</> : <Text>还没有保存</Text>),
});

skill({
  name: 'meet-up',
  description: '约人见面、选碰头的地方。用户问在哪见、去哪自习合适时使用。',
  body: `# 选碰头的地方

1. 读用户常去的地方（places），先从里面选，备注里写了不合适的跳过。
2. 都不合适时再用 place_search 查附近的。
3. 说明选它的理由，只给一处，不列清单。`,
});

function Edit({ name }: { name?: string }) {
  const old = haunts.find((h) => h.name === name);
  const draft = state<Haunt>({ name: old?.name ?? '', where: old?.where ?? '', note: old?.note ?? '' });
  return (
    <Page
      title={name ?? '添加'}
      footer={{
        label: '保存',
        disabled: !draft.name || !draft.where,
        onPress: () => {
          put({ ...draft });
          toast('已保存');
          back();
        },
      }}
    >
      <Section>
        <Field type="text" label="名称" value={draft.name} onChange={(v) => (draft.name = v)} />
        <Field type="text" label="位置" value={draft.where} onChange={(v) => (draft.where = v)} />
        <Field type="text" label="备注" value={draft.note} onChange={(v) => (draft.note = v)} />
      </Section>
    </Page>
  );
}

export default function Home() {
  return (
    <Page title="常去的地方" actions={[{ icon: 'add', label: '添加', onPress: () => open(Edit, {}) }]}>
      <Section empty="还没有保存">{haunts.map((h) => <Line key={h.name} place={h} />)}</Section>
    </Page>
  );
}
