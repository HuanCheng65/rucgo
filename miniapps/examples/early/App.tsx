// 早八：课表上标出早八的课，按天看时提醒早点出门；哪门不用提醒可以关掉。
// 示例应用，用来试改 App（wrap 包课表、after 给 Remi 补一句）。
import { persisted, wrap, after, type Lesson } from 'rucgo';
import { Page, Section, Row, Stack, Badge, Box, Icon, Text, Button } from 'rucgo/ui';

const quiet = persisted<{ names: string[] }>('quiet', { names: [] });

const early = (l: Lesson) => l.fromPeriod <= 2 && !quiet.names.includes(l.name);

wrap('timetable.block@1', (lesson, Original) =>
  early(lesson) ? (
    <Stack gap="xs">
      <Original flex={1} />
      <Badge text="早八" tone="warning" />
    </Stack>
  ) : (
    <Original />
  ),
);

wrap('timetable.lesson@1', (lesson, Original) =>
  early(lesson) ? (
    <Stack gap="s">
      <Original />
      <Box bg="surface" radius="card" pad="l">
        <Stack dir="row" gap="s" align="center">
          <Icon name="alarm" tone="warning" size={18} />
          <Stack flex={1}>
            <Text text={lesson.room ? `早八，去${lesson.room}` : '早八'} role="bodyMedium" />
          </Stack>
          <Button muted onPress={() => quiet.names.push(lesson.name)}>不再提醒</Button>
        </Stack>
      </Box>
    </Stack>
  ) : (
    <Original />
  ),
);

after('agent.prompt.turn@1', (sections) =>
  quiet.names.length
    ? [...sections, { id: 'early', text: `用户不需要早八提醒的课：${quiet.names.join('、')}。` }]
    : sections,
);

export default function Home() {
  return (
    <Page title="早八">
      <Section title="不再提醒" empty="课表里的早八都会标出">
        {quiet.names.map((name) => (
          <Row
            key={name}
            title={name}
            swipe={[{ label: '恢复', onPress: () => quiet.names.splice(quiet.names.indexOf(name), 1) }]}
          />
        ))}
      </Section>
    </Page>
  );
}
