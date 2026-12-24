// 共用外壳：just-bash 加一张挂载表。Remi 和建应用都用它；建应用另外加 rucgo 命令（见 studio/studio.ts）。
//
// 挂载有两种：
// - files：内存里的一组文件（/sdk、/docs、/skills 这类随 App 带的说明），可以只读。
// - dir：宿主那边的一个真实文件夹（/app 是草稿目录，/work 是对话的工作区，/apps/<id> 是装上的应用），
//   经同步桥 rucgo.fs 读写，规矩（只读、大小、隐藏文件）由宿主管，这里只把结果交给命令。
// /tmp 是内存里的一块，可写，用完就丢；没挂到的地方（根目录）只读。
import { Bash, defineCommand, InMemoryFs, MountableFs, type CustomCommand, type IFileSystem } from 'just-bash/browser';

export type MountSpec =
  | { at: string; files: Record<string, string>; readOnly?: boolean }
  | { at: string; dir: number; readOnly?: boolean };

/** 开放的命令。 */
export const COMMANDS = [
  'echo', 'cat', 'printf', 'ls', 'mkdir', 'rmdir', 'touch', 'rm', 'cp', 'mv', 'pwd', 'head', 'tail', 'wc', 'stat',
  'grep', 'egrep', 'fgrep', 'rg', 'sed', 'awk', 'sort', 'uniq', 'cut', 'paste', 'tr', 'nl', 'tee', 'find', 'basename',
  'dirname', 'tree', 'xargs', 'true', 'false', 'jq', 'diff', 'seq', 'expr', 'date', 'which', 'help', 'tac', 'column',
] as const;

/** 输出最多给模型看多少（与 pi 相同的思路：截断并说明）。 */
const MAX_LINES = 400;
const MAX_CHARS = 30000;

export function clip(s: string) {
  let lines = s.split('\n');
  let note = '';
  if (lines.length > MAX_LINES) {
    note = `\n[输出共 ${lines.length} 行，只显示前 ${MAX_LINES} 行]`;
    lines = lines.slice(0, MAX_LINES);
  }
  let out = lines.join('\n');
  if (out.length > MAX_CHARS) {
    out = out.slice(0, MAX_CHARS);
    note = `\n[输出过长，只显示前 ${MAX_CHARS} 个字符]`;
  }
  return out + note;
}

/** 交给宿主运行的一条 python 命令。stdin 与结果的 stdout 是 base64。 */
export interface PythonCall {
  op: 'python';
  args: string[];
  cwd: string;
  env: Record<string, string>;
  stdin?: string;
}

export interface PythonReply {
  stdout: string;
  stderr: string;
  exitCode: number;
}

export type RunPython = (call: PythonCall) => Promise<PythonReply>;

export interface ShellOptions {
  mounts: MountSpec[];
  cwd: string;
  /** 另加的命令（建应用的 rucgo）。 */
  commands?: CustomCommand[];
  /** 模型常顺手去找、这里没有的命令：名字与该用什么。 */
  missing?: [string, string][];
  /** 给了才有 python、python3、pip、pip3。 */
  python?: RunPython;
}

export interface ShellResult {
  stdout: string;
  stderr: string;
  exitCode: number;
  /** 这条命令写过的挂载点（如 /app）。 */
  wrote: string[];
}

const WRITES = new Set(['writeFile', 'appendFile', 'mkdir', 'createExclusive', 'rm', 'cp', 'mv', 'chmod', 'symlink', 'link', 'utimes']);

function fsError(code: string, op: string, path: string, detail?: string) {
  const text: Record<string, string> = {
    ENOENT: 'no such file or directory',
    EEXIST: 'file already exists',
    ENOTDIR: 'not a directory',
    EISDIR: 'illegal operation on a directory',
    ENOTEMPTY: 'directory not empty',
    EROFS: 'read-only file system',
    EACCES: 'permission denied',
    EFBIG: 'file too large',
    ENOSPC: 'no space left on device',
    EPERM: 'operation not permitted',
    EINVAL: 'invalid argument',
  };
  const e = new Error(`${code}: ${text[code] ?? 'error'}${detail ? `（${detail}）` : ''}, ${op} '${path}'`) as Error & { code: string };
  e.code = code;
  return e;
}

/** 只读：读照常，写一律 EROFS。 */
function readOnly(fs: IFileSystem, at: string): IFileSystem {
  return new Proxy(fs, {
    get(target, key) {
      if (typeof key === 'string' && WRITES.has(key)) {
        return async (path: string) => {
          throw fsError('EROFS', key, `${at}${path}`);
        };
      }
      const v = (target as any)[key];
      return typeof v === 'function' ? v.bind(target) : v;
    },
  });
}

/** 写成功了记一笔：这条命令改过哪个挂载点。 */
function tracked(fs: IFileSystem, mark: () => void): IFileSystem {
  return new Proxy(fs, {
    get(target, key) {
      const v = (target as any)[key];
      if (typeof v !== 'function') return v;
      if (typeof key === 'string' && WRITES.has(key)) {
        return async (...args: unknown[]) => {
          const r = await v.apply(target, args);
          mark();
          return r;
        };
      }
      return v.bind(target);
    },
  });
}

/** 去掉路径里的 . 与 ..。 */
export function normalize(path: string) {
  const out: string[] = [];
  for (const part of path.split('/')) {
    if (part === '' || part === '.') continue;
    if (part === '..') out.pop();
    else out.push(part);
  }
  return '/' + out.join('/');
}

declare const sendMessage: (channel: string, payload: unknown) => any;

type Encoding = 'utf8' | 'utf-8' | 'ascii' | 'binary' | 'base64' | 'hex' | 'latin1';
type EncodingOption = { encoding?: Encoding | null } | Encoding | null | undefined;

function encodingOf(o: EncodingOption): Encoding {
  return (typeof o === 'string' ? o : o?.encoding) ?? 'utf8';
}

/** 命令按各种编码给的内容 → 字节。重定向写进来的是 binary（一个字符一个字节）。 */
function toBytes(content: string | Uint8Array, o: EncodingOption): Uint8Array {
  if (typeof content !== 'string') return content;
  switch (encodingOf(o)) {
    case 'binary':
    case 'latin1':
    case 'ascii':
      return Uint8Array.from(content, (c) => c.charCodeAt(0) & 0xff);
    case 'base64':
      return Uint8Array.from(atob(content), (c) => c.charCodeAt(0));
    case 'hex':
      return Uint8Array.from(content.match(/../g) ?? [], (h) => parseInt(h, 16));
    default:
      return new TextEncoder().encode(content);
  }
}

function fromBytes(bytes: Uint8Array, o: EncodingOption): string {
  switch (encodingOf(o)) {
    case 'binary':
    case 'latin1':
    case 'ascii': {
      let s = '';
      for (const b of bytes) s += String.fromCharCode(b);
      return s;
    }
    case 'base64': {
      let s = '';
      for (const b of bytes) s += String.fromCharCode(b);
      return btoa(s);
    }
    case 'hex':
      return Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
    default:
      return new TextDecoder().decode(bytes);
  }
}

/** 宿主文件夹，经同步桥 rucgo.fs。宿主答 {e: 错误码, m?: 说明} 表示失败。 */
class BridgeFs implements IFileSystem {
  constructor(private readonly dir: number, private readonly at: string) {}

  private call(op: string, path: string, ...args: unknown[]) {
    const r = sendMessage('rucgo.fs', [op, this.dir, path, ...args]);
    if (r && typeof r === 'object' && !Array.isArray(r) && typeof r.e === 'string') {
      throw fsError(r.e, op, `${this.at}${path === '/' ? '' : path}`, r.m);
    }
    return r;
  }

  private stats(r: any) {
    return {
      isFile: r.t === 'f',
      isDirectory: r.t === 'd',
      isSymbolicLink: false,
      mode: r.t === 'd' ? 0o755 : 0o644,
      size: r.s ?? 0,
      mtime: new Date(r.m ?? 0),
    };
  }

  // 桥上走 UTF-8 文字；不是文字的（图片、Office 文件）按字节走 base64，复制、重定向才不会弄坏。
  async readFile(path: string, options?: EncodingOption) {
    const enc = encodingOf(options);
    if (enc === 'utf8' || enc === 'utf-8') return this.call('read', path) as string;
    return fromBytes(await this.readFileBuffer(path), enc);
  }
  async readFileBytes(path: string) {
    return this.readFile(path, 'binary');
  }
  async readFileBuffer(path: string) {
    return toBytes(this.call('readBytes', path) as string, 'base64');
  }
  async writeFile(path: string, content: string | Uint8Array, options?: EncodingOption) {
    this.put('write', path, toBytes(content, options));
  }
  async appendFile(path: string, content: string | Uint8Array, options?: EncodingOption) {
    this.put('append', path, toBytes(content, options));
  }
  private put(op: 'write' | 'append', path: string, bytes: Uint8Array) {
    let text: string;
    try {
      text = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(bytes);
    } catch {
      this.call(`${op}Bytes`, path, fromBytes(bytes, 'base64'));
      return;
    }
    this.call(op, path, text);
  }
  async exists(path: string) {
    return this.call('stat', path) != null;
  }
  async stat(path: string) {
    const r = this.call('stat', path);
    if (r == null) throw fsError('ENOENT', 'stat', `${this.at}${path}`);
    return this.stats(r);
  }
  async lstat(path: string) {
    return this.stat(path);
  }
  async mkdir(path: string, options?: { recursive?: boolean }) {
    this.call('mkdir', path, !!options?.recursive);
  }
  async readdir(path: string) {
    return (this.call('ls', path) as { n: string }[]).map((x) => x.n);
  }
  async readdirWithFileTypes(path: string) {
    return (this.call('ls', path) as { n: string; t: string }[]).map((x) => ({
      name: x.n,
      isFile: x.t === 'f',
      isDirectory: x.t === 'd',
      isSymbolicLink: false,
    }));
  }
  async rm(path: string, options?: { recursive?: boolean; force?: boolean }) {
    this.call('rm', path, !!options?.recursive, !!options?.force);
  }
  async cp(src: string, dest: string, options?: { recursive?: boolean }) {
    this.call('cp', src, dest, !!options?.recursive);
  }
  async mv(src: string, dest: string) {
    this.call('mv', src, dest);
  }
  resolvePath(base: string, path: string) {
    return normalize(path.startsWith('/') ? path : `${base}/${path}`);
  }
  getAllPaths() {
    return this.call('all', '/') as string[];
  }
  async chmod(path: string) {
    await this.stat(path);
  }
  async symlink(_target: string, linkPath: string) {
    throw fsError('EPERM', 'symlink', `${this.at}${linkPath}`, '这里不能建链接');
  }
  async link(_existing: string, newPath: string) {
    throw fsError('EPERM', 'link', `${this.at}${newPath}`, '这里不能建链接');
  }
  async readlink(path: string): Promise<string> {
    throw fsError('EINVAL', 'readlink', `${this.at}${path}`);
  }
  async realpath(path: string) {
    await this.stat(path);
    return normalize(path);
  }
  async utimes(path: string) {
    await this.stat(path);
  }
}

export class Shell {
  readonly fs: MountableFs;
  private readonly bash: Bash;
  private readonly readOnly: string[];
  private wrote = new Set<string>();

  constructor(opts: ShellOptions) {
    this.fs = new MountableFs({ base: readOnly(new InMemoryFs(), '') });
    this.readOnly = opts.mounts.filter((m) => m.readOnly).map((m) => m.at);
    this.fs.mount('/tmp', new InMemoryFs());
    for (const m of opts.mounts) {
      let fs: IFileSystem =
        'files' in m
          ? new InMemoryFs(Object.fromEntries(Object.entries(m.files).map(([p, c]) => [`/${p}`, c])))
          : new BridgeFs(m.dir, m.at);
      if (m.readOnly) fs = readOnly(fs, m.at);
      this.fs.mount(m.at, tracked(fs, () => this.wrote.add(m.at)));
    }
    const missing = (opts.missing ?? []).map(([name, hint]) =>
      defineMissing(name, hint),
    );
    this.bash = new Bash({
      fs: this.fs,
      cwd: opts.cwd,
      commands: [...COMMANDS],
      customCommands: [...(opts.commands ?? []), ...(opts.python ? pythonCommands(opts.python) : []), ...missing],
      // 死循环靠它挡住；每条命令在 QuickJS 里约 0.1 ms。
      executionLimits: { maxCommandCount: 20000, maxLoopIterations: 20000 },
      env: { HOME: opts.cwd, PATH: '/bin' },
    });
  }

  /** 跑一条命令。 */
  async exec(command: string): Promise<ShellResult> {
    this.wrote = new Set();
    let r: { stdout: string; stderr: string; exitCode: number };
    try {
      r = await this.bash.exec(command);
    } catch (e: any) {
      // 重定向（> 文件）写失败时 just-bash 直接抛出，整条命令到此为止。
      r = { stdout: '', stderr: `bash: ${e?.message ?? e}\n`, exitCode: 1 };
    }
    let stderr = r.stderr;
    const ro = this.readOnly.filter((at) => stderr.includes('EROFS') && stderr.includes(`'${at}/`));
    if (ro.length) stderr += `${ro.join('、')} 是只读的\n`;
    return { stdout: clip(r.stdout), stderr: clip(stderr), exitCode: r.exitCode, wrote: [...this.wrote] };
  }

  /** 读一个文件；不存在为 null。 */
  async read(path: string): Promise<string | null> {
    const p = normalize(path);
    if (!(await this.fs.exists(p))) return null;
    if ((await this.fs.stat(p)).isDirectory) throw fsError('EISDIR', 'read', p);
    return this.fs.readFile(p);
  }

  /** 写一个文件（连同缺的上级目录）。 */
  async write(path: string, content: string) {
    const p = normalize(path);
    await this.fs.mkdir(p.slice(0, p.lastIndexOf('/')) || '/', { recursive: true });
    await this.fs.writeFile(p, content);
  }

  /** [dir] 下的全部文件，路径相对 [dir]。 */
  async tree(dir: string): Promise<Record<string, string>> {
    const out: Record<string, string> = {};
    const walk = async (d: string) => {
      if (!(await this.fs.exists(d))) return;
      for (const name of await this.fs.readdir(d)) {
        const p = `${d}/${name}`;
        if ((await this.fs.stat(p)).isDirectory) await walk(p);
        else out[p.slice(dir.length + 1)] = await this.fs.readFile(p);
      }
    };
    await walk(dir);
    return out;
  }

  async exists(path: string) {
    return this.fs.exists(normalize(path));
  }
}

function pythonCommands(run: RunPython) {
  const command = (name: string, before: string[]) =>
    defineCommand(name, async (args, ctx) => {
      const r = await run({
        op: 'python',
        args: [...before, ...args],
        cwd: ctx.cwd,
        // HOME、PATH 由 Python 那边定。
        env: Object.fromEntries(Object.entries(ctx.exportedEnv ?? {}).filter(([k]) => !['HOME', 'PATH', 'PWD', 'OLDPWD'].includes(k))),
        // ctx.stdin 一个字符一个字节。
        stdin: ctx.stdin ? btoa(ctx.stdin as unknown as string) : undefined,
      });
      return { stdout: atob(r.stdout), stdoutKind: 'bytes', stderr: r.stderr, exitCode: r.exitCode };
    });
  return [command('python', []), command('python3', []), command('pip', ['-m', 'pip']), command('pip3', ['-m', 'pip'])];
}

function defineMissing(name: string, hint: string) {
  return defineCommand(name, async () => ({ stdout: '', stderr: `${name}：这个环境没有 ${name}。${hint}\n`, exitCode: 127 }));
}
