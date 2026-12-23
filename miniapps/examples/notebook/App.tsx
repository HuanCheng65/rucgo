// 主题记忆：整个代替 Remi 自带的记忆，换成按主题写的文档。示例应用，用来试 replace、常驻动作、对话开头的
// 资料、文件与以前的对话：自带记忆能做的，应用只用公开的写法也都做得到。
import { stored, resource, state, files, conversations, action, after, wrap, replace, open, back, confirm, s, format } from 'rucgo';
import { Page, Section, Row, Field, Loaded, Toggle } from 'rucgo/ui';

replace('remi.memory');

interface Topic {
  name: string;
  /** 一句话说里面有什么，对话开头只给 Remi 看这句。 */
  summary: string;
  updated: string;
}

/** 目录。正文在 topics/<名字>.md。 */
const topics = stored<Topic[]>('topics', []);
const settings = stored('settings', { on: true });

const fileOf = (name: string) => `topics/${name.replace(/[\\/:*?"<>|.\s]+/g, '_')}.md`;
const find = (name: string) => topics.find((t) => t.name === name);

async function save(name: string, summary: string, content: string) {
  await files.write(fileOf(name), content);
  const topic = { name, summary, updated: new Date().toISOString() };
  const i = topics.findIndex((t) => t.name === name);
  if (i < 0) topics.push(topic);
  else topics[i] = topic;
}

async function remove(name: string) {
  const i = topics.findIndex((t) => t.name === name);
  if (i < 0) return;
  topics.splice(i, 1);
  await files.remove(fileOf(name));
}

export const read = action(
  {
    describe: '读一篇主题文档的全文。<topics> 里只有一句话的说明，要用到细节时先读。',
    input: s.object({ topic: s.string('<topics> 里的主题名') }),
    output: s.object({ content: s.string() }),
    always: true,
  },
  async ({ topic }) => {
    const content = find(topic) && (await files.read(fileOf(topic)));
    if (content == null) throw new Error(`没有「${topic}」这个主题，现有：${topics.map((t) => t.name).join('、') || '无'}`);
    return { content };
  },
);

export const write = action(
  {
    describe: '新建或改写一篇主题文档。改写要先读出全文，交回改好的整篇；同一件事只写在一个主题里。',
    input: s.object({
      topic: s.string('主题名，如「自习」'),
      summary: s.string('一句话说明里面有什么，30 字以内'),
      content: s.string('整篇正文，Markdown'),
    }),
    output: s.object({ topics: s.number('现在有几个主题') }),
    always: true,
  },
  async ({ topic, summary, content }) => {
    await save(topic, summary, content);
    return { topics: topics.length };
  },
);

export const past = action(
  {
    describe: '在以前的对话里找用户说过的话和当时的回答。',
    input: s.object({ query: s.string('几个词，空格分开，要同时出现') }),
    output: s.object({ found: s.list({ at: s.string(), question: s.string(), answer: s.string() }) }),
    always: true,
  },
  async ({ query }) => ({
    found: (await conversations.search(query, { limit: 5 })).map((e) => ({
      at: format.time(e.at),
      question: e.question,
      answer: e.answer,
    })),
  }),
);

after('agent.prompt.opening@1', (blocks) =>
  settings.on
    ? [
        ...blocks,
        {
          tag: 'topics',
          text: topics.map((t) => `${t.name}：${t.summary}`).join('\n') || '还没有主题。',
          facts: Object.fromEntries(topics.map((t) => [t.name, { label: `主题 ${t.name}`, value: t.summary }])),
        },
      ]
    : blocks,
);

after('agent.prompt.session@1', (prompt) =>
  settings.on
    ? {
        ...prompt,
        system: [
          ...prompt.system,
          {
            id: 'topics_use',
            text: `<topics_use>
- <topics> 是你按主题写下的关于用户的文档，每行是主题名和一句说明。办理和回答前看有没有相关的，有就先读全文。
- 用户说到以后还用得上、学校系统里查不到的事，写进对应的主题；课表、余额、成绩随时能查，不写。
</topics_use>
`,
          },
        ],
      }
    : prompt,
);

wrap('remi.settings@1', () => (
  <Section title="主题记忆">
    <Toggle label="使用主题记忆" value={settings.on} onChange={(on) => (settings.on = on)} />
    <Row title="主题" value={`${topics.length} 个`} onPress={() => open(Home)} />
  </Section>
));

function Document({ name }: { name: string }) {
  const text = resource(() => files.read(fileOf(name)));
  const draft = state({ text: null as string | null });
  return (
    <Page
      title={name}
      footer={{
        label: '保存',
        disabled: draft.text === null,
        onPress: async () => {
          await save(name, find(name)?.summary ?? name, draft.text ?? '');
          back();
        },
      }}
    >
      <Loaded value={text}>
        {(content) => (
          <Section>
            <Field type="text" label="正文" lines={8} value={draft.text ?? content ?? ''} onChange={(v) => (draft.text = v)} />
          </Section>
        )}
      </Loaded>
    </Page>
  );
}

export default function Home() {
  return (
    <Page title="主题记忆">
      <Section empty="Remi 记下的事会按主题列在这里">
        {topics.map((t) => (
          <Row
            key={t.name}
            title={t.name}
            meta={t.summary}
            onPress={() => open(Document, { name: t.name })}
            swipe={[
              {
                label: '删除',
                onPress: async () => {
                  if (await confirm({ title: `删除「${t.name}」？`, message: '删除后不能恢复', action: '删除' })) await remove(t.name);
                },
              },
            ]}
          />
        ))}
      </Section>
    </Page>
  );
}
