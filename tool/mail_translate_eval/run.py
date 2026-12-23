"""邮件翻译提示词的对比：每种做法各译一遍，核对格式。给了 JUDGE_MODEL 才让模型两两盲评。

HOWS 是做法，逗号分隔：plain（一句话提示词）或提示词文件名，后面可加 +think（先思考）、+again（再译一遍）。
MAILS 是邮件文件，逗号分隔。

环境变量 RUCGO_LLM_BASE_URL、RUCGO_LLM_KEY、RUCGO_LLM_MODEL；OUT 是输出目录。
"""
import json, os, re, time, urllib.request
from concurrent.futures import ThreadPoolExecutor as Pool
here = os.path.dirname(os.path.abspath(__file__))
E = os.environ
BASE, KEY, MODEL = E['RUCGO_LLM_BASE_URL'].rstrip('/'), E['RUCGO_LLM_KEY'], E['RUCGO_LLM_MODEL']
JUDGE = E.get('JUDGE_MODEL')
OUT = E.get('OUT', 'out'); os.makedirs(OUT, exist_ok=True)
def system(name): return PLAIN if name == 'plain' else open(f'{here}/{name}.md', encoding='utf-8').read().replace('{target}', '简体中文')
PLAIN = '把 <mail> 里的邮件翻译成简体中文。每个 <p id="…"> 是一段，按原样的 <p id="…">译文</p> 输出，保留 <x1> 这类标记，只输出译文。'
AGAIN = '再译一遍，让它更好。对照原文检查有没有漏译、错译，读起来不像中文的句子重写。按同样的格式输出整封。'

def chat(messages, model=MODEL, think=None):
    body = {'model': model, 'messages': messages, 'thinking': {'type': 'enabled' if think else 'disabled'}}
    if think: body['reasoning_effort'] = think
    for n in range(4):
        t = time.time()
        try:
            r = urllib.request.Request(BASE + '/chat/completions', json.dumps(body).encode(), {'Authorization': 'Bearer ' + KEY, 'Content-Type': 'application/json'})
            d = json.load(urllib.request.urlopen(r, timeout=400))
            return d['choices'][0]['message']['content'], {'s': round(time.time() - t, 1), 'in': d['usage']['prompt_tokens'], 'out': d['usage']['completion_tokens']}
        except Exception as e:
            err = e; time.sleep(3 * (n + 1))
    raise err

def source(m): return '\n'.join(f'<p id="{i}">{p}</p>' for i, p in enumerate(m['p']))
def user(m): return f"<context>\n{m['context']}\n</context>\n<mail>\n{source(m)}\n</mail>"
def check(m, text):
    got = dict(re.findall(r'<p id="(\d+)">(.*?)</p>', text, re.S)); bad = []
    if list(got) != [str(i) for i in range(len(m['p']))]: bad.append('段落对不上：' + ','.join(got))
    for i, p in enumerate(m['p']):
        tags = lambda s: sorted(re.findall(r'</?x\d+/?>', s))
        if tags(p) != tags(got.get(str(i), '')): bad.append(f'第 {i} 段标记对不上')
    return bad
def translate(m, how):
    base = [{'role': 'system', 'content': system(how.split('+')[0])}, {'role': 'user', 'content': user(m)}]
    text, u = chat(base, think='low' if '+think' in how else None)
    if '+again' in how:
        text, v = chat(base + [{'role': 'assistant', 'content': text}, {'role': 'user', 'content': AGAIN}])
        u = {k: round(u[k] + v[k], 1) for k in u}
    return {'text': text, 'use': u, 'bad': check(m, text)}
def judge(m, a, b):
    q = f'''下面是一封邮件和两份简体中文译文。你是资深译审，判断哪一份更好。先看准确（错译、漏译、语气强弱、数字与条件），再看中文是否自然、语气是否得体、术语是否统一。
<原文>\n{source(m)}\n</原文>\n<译文甲>\n{a}\n</译文甲>\n<译文乙>\n{b}\n</译文乙>
只输出 JSON：{{"winner":"甲|乙|平","errors_a":["甲里确实译错或漏译的地方"],"errors_b":["乙里的"],"why":"一句话"}}'''
    t, _ = chat([{'role': 'user', 'content': q}], JUDGE, 'high')
    return json.loads(re.search(r'\{.*\}', t, re.S)[0])

mails = [m for f in E.get('MAILS', 'mails.json').split(',') for m in json.load(open(f'{here}/{f}', encoding='utf-8'))]
HOWS = E.get('HOWS', 'plain,prompt,prompt+think,prompt+again').split(',')
PAIRS = [(HOWS[0], h) for h in HOWS[1:]]
with Pool(8) as pool:
    done = {(m['id'], h): pool.submit(translate, m, h) for m in mails for h in HOWS}
    res = {k: f.result() for k, f in done.items()}
    json.dump({'/'.join(k): v for k, v in res.items()}, open(OUT + '/translations.json', 'w'), ensure_ascii=False, indent=1)
    jobs = []
    for m in mails if JUDGE else []:
        for x, y in PAIRS:
            for a, b in [(x, y), (y, x)]:
                jobs.append((m['id'], a, b, pool.submit(judge, m, res[m['id'], a]['text'], res[m['id'], b]['text'])))
    votes = []
    for i, a, b, f in jobs:
        try: v = f.result()
        except Exception as e: v = {'winner': '出错', 'why': str(e)}
        votes.append({'mail': i, 'a': a, 'b': b, 'won': {'甲': a, '乙': b}.get(v['winner'], v['winner']), **v})
json.dump(votes, open(OUT + '/votes.json', 'w'), ensure_ascii=False, indent=1)
for x, y in PAIRS if JUDGE else []:
    w = [v['won'] for v in votes if {v['a'], v['b']} == {x, y}]
    print(f'{x} 对 {y}：', {k: w.count(k) for k in sorted(set(w))})
for h in HOWS:
    r = [res[m['id'], h] for m in mails]
    print(h, '平均', round(sum(x['use']['s'] for x in r) / len(r), 1), '秒，输入', sum(x['use']['in'] for x in r), '输出', sum(x['use']['out'] for x in r), '格式问题', [x['bad'] for x in r if x['bad']])
