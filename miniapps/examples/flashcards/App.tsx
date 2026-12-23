// 单词卡：一叠卡片，点一下翻面，右滑记住了，左滑放到最后再看一遍。
//
// 用来示范动效：卡片跟着手指走、边走边转、底色随方向变，都是从同一个 x 换算出来的；松手时在 onEnd 里
// 按位置和速度决定划走还是弹回。翻面、下面几张往上顶是「数变了就动过去」。
import { state, stored } from 'rucgo';
import {
  Button, Canvas, clock, follow, frame, Gesture, Grid, Label, Layers, Message, Motion, motion, Page, Path, Section, Text, Toggle, type MotionValue, type Num,
} from 'rucgo/ui';

interface Word {
  id: string;
  text: string;
  meaning: string;
}

const data = stored('words', {
  queue: [
    { id: 'w1', text: 'resilient', meaning: '有韧性的，能很快恢复的' },
    { id: 'w2', text: 'ambiguous', meaning: '模棱两可的' },
    { id: 'w3', text: 'meticulous', meaning: '一丝不苟的' },
    { id: 'w4', text: 'pragmatic', meaning: '务实的' },
    { id: 'w5', text: 'inevitable', meaning: '不可避免的' },
  ] as Word[],
  known: 0,
  wave: true,
});

const OUT = 420;

function answer(known: boolean) {
  const [first, ...rest] = data.queue;
  data.queue = known ? rest : [...rest, first];
  if (known) data.known++;
}

/** 最上面那张：能拖、能翻。 */
function TopCard({ word }: { word: Word }) {
  const x = motion(0);
  const s = state({ back: false });
  const turn = follow(s.back ? 180 : 0, { spring: 'gentle' });
  const press = motion(0);

  const done = async (known: boolean) => {
    if (await x.to(known ? OUT : -OUT, { duration: 180, curve: 'exit' })) answer(known);
  };

  return (
    <Gesture
      press={press}
      onTap={() => (s.back = !s.back)}
      drag={{ x, onEnd: (e) => (Math.abs(e.x + e.vx * 0.2) > 110 ? done(e.x + e.vx * 0.2 > 0) : x.to(0)) }}
    >
      <Motion
        x={x}
        rotate={x.map([-OUT, OUT], [-16, 16], { extend: true })}
        scale={press.map([0, 1], [1, 0.98])}
      >
        <Layers>
          <Face x={x} rotateY={turn} opacity={turn.map([89, 90], [1, 0])}>
            <Text role="headlineLarge" align="center">{word.text}</Text>
          </Face>
          <Face x={x} rotateY={turn.map([0, 180], [-180, 0])} opacity={turn.map([89, 90], [0, 1])}>
            <Text role="titleLarge" align="center">{word.meaning}</Text>
          </Face>
        </Layers>
      </Motion>
    </Gesture>
  );
}

function Face({ x, rotateY, opacity, children }: { x: MotionValue; rotateY: Num; opacity: Num; children?: JSX.Element }) {
  return (
    <Motion rotateY={rotateY} opacity={opacity} radius={20} height={220} bg={x.map([-OUT, 0, OUT], ['warning', 'surface', 'positive'])}>
      <Layers height={220} align="center">
        {children}
      </Layers>
    </Motion>
  );
}

function Deck() {
  // 后面的先画。只画三张，换了最上面一张时，下面的往上顶。
  const shown = data.queue.slice(0, 3);
  return (
    <Layers height={260}>
      {shown.map((w, i) => (
        <Motion key={w.id} y={i * 14} scale={1 - i * 0.05} opacity={i === 2 ? 0.6 : 1} from={{ y: 40, opacity: 0 }}>
          {i === 0 ? <TopCard word={w} /> : <Motion height={220} radius={20} bg="surface" />}
        </Motion>
      )).reverse()}
    </Layers>
  );
}

/** 记住的个数，后面一条水波。 */
function Progress() {
  const total = data.known + data.queue.length;
  const level = follow(total ? data.known / total : 0, { spring: 'gentle' });
  return (
    <Canvas height={96} label={`已记住 ${data.known} 个，共 ${total} 个`}>
      {({ w, h }) => (
        <>
          <Path
            tone="accent"
            opacity={0.16}
            d={frame({ t: clock, level, w, h }, ({ t, level, w, h }) => {
              const y = h - level * (h - 16) - 8;
              let d = `M0 ${h}`;
              for (let i = 0; i <= 24; i++) d += ` L${(w * i) / 24} ${(y + Math.sin(i / 3 + t * 2) * 5).toFixed(1)}`;
              return d + ` L${w} ${h} Z`;
            })}
          />
          <Label x={w / 2} y={h / 2} align="center" valign="middle" role="headlineSmall" text={`${data.known} / ${total}`} />
        </>
      )}
    </Canvas>
  );
}

export default function App() {
  return (
    <Page title="单词卡">
      {data.queue.length ? <Deck /> : <Message kind="empty" text="都记住了" />}
      {data.queue.length > 0 && (
        <Grid columns={2} gap="m">
          <Button onPress={() => answer(false)}>再看一遍</Button>
          <Button onPress={() => answer(true)}>记住了</Button>
        </Grid>
      )}
      {data.wave && <Progress />}
      <Section>
        <Toggle label="显示进度" value={data.wave} onChange={(v) => (data.wave = v)} />
      </Section>
    </Page>
  );
}
