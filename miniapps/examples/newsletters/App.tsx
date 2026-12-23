// 订阅归档：把能退订的邮件按发件人列出来，一起归档或删除；选中的发件人以后来信自动归档。
// 示例应用，用来试读邮件、整理邮件（撤销由 RUCGo 提供）和后台收到新邮件。
import { stored, resource, mail, on, open, type Mail } from 'rucgo';
import { Page, Section, Row, Toggle, Button, Loaded, Text } from 'rucgo/ui';

/** 来信自动归档的发件地址。 */
const auto = stored<string[]>('auto', []);

on('mail', null, async (m) => {
  if (m.subscription && auto.includes(m.from.address)) await mail.archive(m.mailId);
});

const recent = resource(() => mail.list({ days: 90, limit: 200 }));

function senders(mails: Mail[]) {
  const groups = new Map<string, Mail[]>();
  for (const m of mails) if (m.subscription) groups.set(m.from.address, [...(groups.get(m.from.address) ?? []), m]);
  return [...groups.values()].sort((a, b) => b.length - a.length);
}

export default function Home() {
  return (
    <Page title="订阅归档">
      <Loaded value={recent}>
        {({ mails }) => (
          <Section empty="最近 90 天没有订阅邮件">
            {senders(mails).map((list) => (
              <Row
                key={list[0].from.address}
                title={list[0].from.name || list[0].from.address}
                meta={list[0].title}
                value={`${list.length} 封`}
                onPress={() => open(Sender, { address: list[0].from.address })}
              />
            ))}
          </Section>
        )}
      </Loaded>
    </Page>
  );
}

function Sender({ address }: { address: string }) {
  const list = (recent.data?.mails ?? []).filter((m) => m.subscription && m.from.address === address);
  const ids = list.slice(0, 100).map((m) => m.id);
  const on = auto.includes(address);
  return (
    <Page title={list[0]?.from.name || address}>
      <Section>
        <Toggle
          label="来信自动归档"
          value={on}
          onChange={(v) => {
            if (v) auto.push(address);
            else auto.splice(auto.indexOf(address), 1);
          }}
        />
      </Section>
      <Section title={`${list.length} 封`} empty="没有这位发件人的邮件">
        {list.map((m) => (
          <Row key={m.id} title={m.title} meta={m.at.slice(0, 10)} onPress={() => open(Letter, { id: m.id, title: m.title })} />
        ))}
      </Section>
      {ids.length > 0 && (
        <Section>
          <Row title="全部归档" onPress={() => mail.archive(ids)} />
          <Row title="全部删除" onPress={() => mail.trash(ids)} />
        </Section>
      )}
    </Page>
  );
}

function Letter({ id, title }: { id: string; title: string }) {
  const letter = resource(() => mail.get(id));
  return (
    <Page title={title}>
      <Loaded value={letter}>{(m) => <Section><Text>{m.text}</Text></Section>}</Loaded>
    </Page>
  );
}
