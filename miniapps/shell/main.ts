// shell.js 的入口：给 QuickJS 里的宿主用的几个全局函数。Remi 和建应用共用这一个文件，
// 开环境时用 profile 说是哪一边：studio 带 rucgo 和编译，remi 只有外壳。
//
// 宿主那边：__shellStart(json) 建环境；__shellExec(id, 命令)、__shellFs(id, op, 路径, 内容)、
// __shellCompile(id, 入口, 文件) 发起一件事；之后反复排空异步任务、读 __shellTake() 拿到要宿主做的事
// （host 调用）与结果；host 做完调 __hostReply(编号, json)。
import { Shell, type MountSpec, type PythonCall, type PythonReply, type ShellResult } from './shell.ts';
import { Studio, type HostCall, type HostReply } from '../studio/studio.ts';

const REMI_MISSING: [string, string][] = [
  ['node', '计算用 python，或 run_code 工具（JavaScript）。'],
  ['npm', '软件包用 pip install 安装。'],
  ['curl', '联网用 python；学校的数据用工具取。'],
  ['wget', '联网用 python；学校的数据用工具取。'],
  ['sleep', '不需要等。'],
];

interface StartOptions {
  profile: 'studio' | 'remi';
  mounts: MountSpec[];
  cwd?: string;
  apps?: Record<string, any>;
}

const pendingHost = new Map<number, (r: any) => void>();
const outbox: unknown[] = [];
let nextHost = 1;
let shell: Shell | null = null;
let studio: Studio | null = null;

function done(id: number, work: Promise<unknown>, fallback: (e: any) => unknown) {
  work.then(
    (result) => outbox.push({ type: 'done', id, result }),
    (e) => outbox.push({ type: 'done', id, result: fallback(e) }),
  );
}

/** 交给宿主做，等它答复。 */
function askHost<T>(call: HostCall | PythonCall) {
  return new Promise<T>((resolve) => {
    const id = nextHost++;
    pendingHost.set(id, resolve);
    outbox.push({ type: 'host', id, call });
  });
}

const g = globalThis as any;
g.__shellStart = (json: string) => {
  const o: StartOptions = JSON.parse(json);
  if (o.profile === 'studio') {
    studio = new Studio({
      mounts: o.mounts,
      apps: o.apps,
      host: (call: HostCall) => askHost<HostReply>(call),
    });
    shell = studio.shell;
  } else {
    studio = null;
    shell = new Shell({ mounts: o.mounts, cwd: o.cwd ?? '/work', missing: REMI_MISSING, python: (call) => askHost<PythonReply>(call) });
  }
};
g.__shellExec = (id: number, command: string) => {
  done(id, shell!.exec(command), (e): ShellResult => ({ stdout: '', stderr: `${e?.message ?? e}\n`, exitCode: 1, wrote: [] }));
};
/** 文件工具（read / write）走这里，和 bash 看到的是同一张挂载表。失败答 {error}。 */
g.__shellFs = (id: number, op: string, path: string, content?: string) => {
  const work = (async () => {
    switch (op) {
      case 'read':
        return { content: await shell!.read(path) };
      case 'write':
        await shell!.write(path, content ?? '');
        return {};
      case 'exists':
        return { exists: await shell!.exists(path) };
      default:
        throw new Error(`不认识 ${op}`);
    }
  })();
  done(id, work, (e) => ({ error: `${e?.message ?? e}`, code: e?.code }));
};
g.__shellCompile = (id: number, entry?: string, files?: string) => {
  const work = studio!.compile(entry, files ? JSON.parse(files) : undefined);
  done(id, work, (e) => ({ ok: false, problems: [{ file: entry ?? 'App.tsx', message: `${e?.message ?? e}` }] }));
};
g.__hostReply = (id: number, json: string) => {
  const resolve = pendingHost.get(id);
  pendingHost.delete(id);
  resolve?.(JSON.parse(json));
};
g.__shellTake = () => JSON.stringify(outbox.splice(0));
