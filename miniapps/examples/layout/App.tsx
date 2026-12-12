// 渲染器排版的回归样例：第四轮评测截图里出过问题的写法都放在这里。
import { open } from 'rucgo';
import { Page, Section, Row, Stat, Text, Stack, Grid, Ring, Chart, Button } from 'rucgo/ui';

const days = Array.from({ length: 14 }, (_, i) => ({ label: i === 13 ? '今天' : `${17 + i > 30 ? 17 + i - 30 : 17 + i}日`, value: (i * 7) % 5 }));

function Stats() {
  return (
    <Page title="统计">
      <Section title="本月">
        <Stack dir="row" gap="l" align="center">
          <Ring value={62} size={96} thickness={8}>
            <Text text="62%" role="titleMedium" />
          </Ring>
          <Stack gap="xs">
            <Text text="餐饮" role="bodyMedium" />
            <Text text="一共 312.40 元，比上月多 18.00 元，主要花在食堂和咖啡上" role="bodySmall" tone="secondary" />
          </Stack>
        </Stack>
      </Section>
      <Stack align="center" gap="m">
        <Ring value={0} size={200} thickness={10}>
          <Stack align="center" gap="xs">
            <Text text="25:00" role="headlineMedium" numeric />
            <Text text="专注" role="labelMedium" tone="secondary" />
          </Stack>
        </Ring>
        <Button primary onPress={() => {}}>开始专注</Button>
      </Stack>
      <Section title="最近 14 天">
        <Chart kind="bar" height={140} data={days} />
      </Section>
    </Page>
  );
}

export default function Home() {
  return (
    <Page title="排版" actions={[{ icon: 'info', label: '统计', to: Stats }]}>
      <Stat value="140" unit="人" label="东区食堂" caption="11:24 更新" />
      <Grid columns={2}>
        <Stat value="3.62" label="当前绩点" caption="已修 86 学分" />
        <Stat value="3.58" label="加上后" delta={-0.04} caption="预计 6 学分" />
      </Grid>
      <Section title="现在人最少">
        <Stack gap="s">
          <Text role="bodySmall" tone="secondary" text="现在人最少" />
          <Stat value="38" unit="人" label="健身房" />
        </Stack>
      </Section>
      <Section title="上周">
        <Stat value="¥58.60" label="一共花了" />
        <Text text="上周在食堂花得最多，周三晚上买了一次奶茶。正文这类长段文字放在卡片里，左右要和行的文字对齐。" />
        <Row title="餐饮" value="¥57.60" />
      </Section>
      <Button primary onPress={() => {}}>添加课程</Button>
      <Section title="最近 14 天">
        <Chart kind="bar" height={120} data={days} />
      </Section>
      <Row title="打开统计" onPress={() => open(Stats)} />
    </Page>
  );
}
