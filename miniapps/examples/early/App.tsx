// 早八：日程页标出早八的课；哪门不用标，在课程详情里关掉。
// 示例应用，用来试改 App（wrap 往课里加标签、往详情里加一行，after 给 Remi 补一句）。
import { stored, wrap, after, settings, type Lesson } from 'rucgo';
import { Page, Section, Row, Badge, Toggle } from 'rucgo/ui';

const quiet = stored<{ names: string[] }>('quiet', { names: [] });

const early = (l: Lesson) => l.fromPeriod <= 2 && !quiet.names.includes(l.name);

wrap('agenda.lesson@1', (lesson, Original) => (
  <Original>
    <Original.AfterTitle>{early(lesson) && <Badge text="早八" tone="warning" />}</Original.AfterTitle>
  </Original>
));

wrap('agenda.lesson.detail@1', (c, Original) => (
  <Original>
    {c.fromPeriod != null && c.fromPeriod <= 2 && (
      <Toggle
        label="早八标记"
        value={!quiet.names.includes(c.name)}
        onChange={(on) => (quiet.names = on ? quiet.names.filter((n) => n !== c.name) : [...quiet.names, c.name])}
      />
    )}
  </Original>
));

after('agent.prompt.turn@1', (sections) =>
  quiet.names.length
    ? [...sections, { id: 'early', text: `用户不需要早八提醒的课：${quiet.names.join('、')}。` }]
    : sections,
);

settings(Settings);

function Settings() {
  return (
    <Page title="早八">
      <Section title="不标出的课" empty="课表里的早八都会标出">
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
