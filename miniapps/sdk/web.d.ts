// 应用里能用的 Web 标准接口（WHATWG）。只列出 RUCGo 里真有的；用法与浏览器相同，不同处写在各自说明里。
export {};

declare global {
  // ---------------------------------------------------------------- fetch

  type HeadersInit = Headers | [string, string][] | Record<string, string>;
  type BodyInit = string | ArrayBuffer | ArrayBufferView | Blob | FormData | URLSearchParams;
  type RequestRedirect = 'follow' | 'manual' | 'error';

  interface RequestInit {
    method?: string;
    headers?: HeadersInit;
    body?: BodyInit | null;
    /** follow（默认）跟随跳转；manual 交回真的 3xx（途经统一身份认证的登录跳转仍由 App 代走）；error 遇跳转就失败。 */
    redirect?: RequestRedirect;
    signal?: AbortSignal | null;
  }

  interface ResponseInit {
    status?: number;
    statusText?: string;
    headers?: HeadersInit;
  }

  /**
   * 发 HTTP 请求。只能访问 app.json 的 scopes 里声明过的主机：
   * `net:api.example.com` 匿名访问（`net:*.example.com` 是它的各个子域名），
   * `school:jw.ruc.edu.cn` 以用户的身份访问学校系统（统一身份认证、WebVPN 由 App 代走，过期自动重新登录）。
   *   接口没登录时不跳转的系统，自己请求 `https://cas.ruc.edu.cn/cas/login?service=<回调地址>`（回调在声明过的主机上），
   *   回来的 `res.url` 带着一次性票据。
   *
   * 与浏览器不同的地方：
   * - 每个应用有自己的 Cookie，会话自动保持；读不到 Set-Cookie，也设不了 Cookie、User-Agent 请求头；没有 CORS。
   * - 没声明的主机（跳转途中的也算）、用户没登录、要二次验证时，失败的错误带 code：
   *   'denied' | 'not_signed_in' | 'needs_verification'（见 rucgo 的 CapabilityError）。连不上照标准是 TypeError。
   * - 响应体整个收到才交回（最大 10 MB），body 不是边下边给的流。
   * - res.text() 只按 UTF-8 解；GBK 的老页面用 `new TextDecoder('gbk').decode(await res.arrayBuffer())`。
   * - 写应用时试跑（rucgo run）还不能联网，fetch 会失败（code 'denied'）。
   */
  function fetch(input: string | URL | Request, init?: RequestInit): Promise<Response>;

  class Headers {
    constructor(init?: HeadersInit);
    append(name: string, value: string): void;
    delete(name: string): void;
    get(name: string): string | null;
    has(name: string): boolean;
    set(name: string, value: string): void;
    forEach(fn: (value: string, name: string, headers: Headers) => void): void;
    entries(): IterableIterator<[string, string]>;
    keys(): IterableIterator<string>;
    values(): IterableIterator<string>;
    [Symbol.iterator](): IterableIterator<[string, string]>;
  }

  interface Body {
    readonly body: ReadableStream<Uint8Array> | null;
    readonly bodyUsed: boolean;
    arrayBuffer(): Promise<ArrayBuffer>;
    bytes(): Promise<Uint8Array>;
    blob(): Promise<Blob>;
    formData(): Promise<FormData>;
    json(): Promise<any>;
    text(): Promise<string>;
  }

  class Request implements Body {
    constructor(input: string | URL | Request, init?: RequestInit);
    readonly url: string;
    readonly method: string;
    readonly headers: Headers;
    readonly redirect: RequestRedirect;
    readonly signal: AbortSignal;
    readonly body: ReadableStream<Uint8Array> | null;
    readonly bodyUsed: boolean;
    arrayBuffer(): Promise<ArrayBuffer>;
    bytes(): Promise<Uint8Array>;
    blob(): Promise<Blob>;
    formData(): Promise<FormData>;
    json(): Promise<any>;
    text(): Promise<string>;
    clone(): Request;
  }

  class Response implements Body {
    constructor(body?: BodyInit | null, init?: ResponseInit);
    static json(data: unknown, init?: ResponseInit): Response;
    static error(): Response;
    static redirect(url: string | URL, status?: number): Response;
    /** 跳转之后的最终地址。 */
    readonly url: string;
    readonly redirected: boolean;
    readonly status: number;
    readonly ok: boolean;
    readonly statusText: string;
    readonly headers: Headers;
    readonly type: string;
    readonly body: ReadableStream<Uint8Array> | null;
    readonly bodyUsed: boolean;
    arrayBuffer(): Promise<ArrayBuffer>;
    bytes(): Promise<Uint8Array>;
    blob(): Promise<Blob>;
    formData(): Promise<FormData>;
    json(): Promise<any>;
    text(): Promise<string>;
    clone(): Response;
  }

  // ---------------------------------------------------------------- 地址

  class URL {
    constructor(url: string | URL, base?: string | URL);
    static canParse(url: string | URL, base?: string | URL): boolean;
    static parse(url: string | URL, base?: string | URL): URL | null;
    hash: string;
    host: string;
    hostname: string;
    href: string;
    readonly origin: string;
    password: string;
    pathname: string;
    port: string;
    protocol: string;
    search: string;
    readonly searchParams: URLSearchParams;
    username: string;
    toString(): string;
    toJSON(): string;
  }

  class URLSearchParams {
    constructor(init?: string | [string, string][] | Record<string, string> | URLSearchParams | FormData);
    readonly size: number;
    append(name: string, value: string): void;
    delete(name: string, value?: string): void;
    get(name: string): string | null;
    getAll(name: string): string[];
    has(name: string, value?: string): boolean;
    set(name: string, value: string): void;
    sort(): void;
    forEach(fn: (value: string, name: string, params: URLSearchParams) => void): void;
    entries(): IterableIterator<[string, string]>;
    keys(): IterableIterator<string>;
    values(): IterableIterator<string>;
    [Symbol.iterator](): IterableIterator<[string, string]>;
    toString(): string;
  }

  // ---------------------------------------------------------------- 取消

  class AbortController {
    constructor();
    readonly signal: AbortSignal;
    abort(reason?: unknown): void;
  }

  class AbortSignal {
    /** 已经取消了的信号。 */
    static abort(reason?: unknown): AbortSignal;
    /** ms 毫秒后取消（原因是名为 TimeoutError 的 DOMException）。 */
    static timeout(ms: number): AbortSignal;
    static any(signals: AbortSignal[]): AbortSignal;
    readonly aborted: boolean;
    readonly reason: unknown;
    throwIfAborted(): void;
    onabort: ((event: unknown) => void) | null;
    addEventListener(type: 'abort', fn: (event: unknown) => void, options?: { once?: boolean }): void;
    removeEventListener(type: 'abort', fn: (event: unknown) => void): void;
  }

  class DOMException extends Error {
    constructor(message?: string, name?: string);
    readonly code: number;
  }

  // ---------------------------------------------------------------- 编码

  class TextEncoder {
    readonly encoding: 'utf-8';
    encode(input?: string): Uint8Array;
  }

  class TextDecoder {
    /** label 支持 utf-8 与 gbk（gb2312、gb18030 也按 GB18030 解）。 */
    constructor(label?: string, options?: { fatal?: boolean; ignoreBOM?: boolean });
    readonly encoding: string;
    readonly fatal: boolean;
    decode(input?: ArrayBuffer | ArrayBufferView, options?: { stream?: boolean }): string;
  }

  function atob(data: string): string;
  function btoa(data: string): string;
  function structuredClone<T>(value: T): T;
  function queueMicrotask(fn: () => void): void;

  // ---------------------------------------------------------------- 文件与表单

  class Blob {
    constructor(parts?: (string | ArrayBuffer | ArrayBufferView | Blob)[], options?: { type?: string });
    readonly size: number;
    readonly type: string;
    arrayBuffer(): Promise<ArrayBuffer>;
    bytes(): Promise<Uint8Array>;
    text(): Promise<string>;
    slice(start?: number, end?: number, type?: string): Blob;
  }

  class File extends Blob {
    constructor(parts: (string | ArrayBuffer | ArrayBufferView | Blob)[], name: string, options?: { type?: string; lastModified?: number });
    readonly name: string;
    readonly lastModified: number;
  }

  class FormData {
    /** 传入 <form> 元素时，带上表单提交时会带的字段（含隐藏字段），规则与浏览器相同。 */
    constructor(form?: HTMLFormElement, submitter?: Element | null);
    append(name: string, value: string | Blob, filename?: string): void;
    delete(name: string): void;
    get(name: string): string | File | null;
    getAll(name: string): (string | File)[];
    has(name: string): boolean;
    set(name: string, value: string | Blob, filename?: string): void;
    forEach(fn: (value: string | File, name: string, form: FormData) => void): void;
    entries(): IterableIterator<[string, string | File]>;
    [Symbol.iterator](): IterableIterator<[string, string | File]>;
  }

  /** 响应体的流（只为类型完整；响应整个到了才交回，一般直接用 text()、json()、arrayBuffer()）。 */
  interface ReadableStream<R = any> {
    readonly locked: boolean;
    getReader(): { read(): Promise<{ done: boolean; value?: R }>; releaseLock(): void; cancel(reason?: unknown): Promise<void> };
    cancel(reason?: unknown): Promise<void>;
  }

  // ---------------------------------------------------------------- 解析网页（DOMParser）

  /**
   * 把网页文字解析成只读的文档，用法与浏览器相同：
   *
   * ```ts
   * const doc = new DOMParser().parseFromString(await res.text(), 'text/html');
   * const rows = [...doc.querySelectorAll('#grades tbody tr')].map((tr) => [...tr.cells].map((td) => td.textContent.trim()));
   * ```
   *
   * 与浏览器的不同：
   * - 只能解析 'text/html'。
   * - 文档只读：没有 createElement、appendChild、setAttribute、innerHTML 赋值等，调用会报 TypeError。
   * - 没有样式和布局：innerText 按标签猜换行（块级元素、<br>、<p>、表格），不看 CSS。
   * - 文档没有地址：a.href、img.src、form.action 是属性原文，要完整地址用 `new URL(a.getAttribute('href'), res.url)`。
   * - 选择器支持 CSS 选择器第 4 级里常用的部分（含 :not、:is、:where、:has、:nth-child(An+B of S)、:nth-of-type），
   *   不支持的写法（伪元素、:contains 等）报 SyntaxError，不会悄悄返回空。
   * - querySelectorAll、children、getElementsBy… 返回普通数组（多一个 item 方法），不会随文档变化。
   */
  class DOMParser {
    constructor();
    parseFromString(string: string, type: 'text/html'): Document;
  }

  type NodeListOf<T> = T[] & { item(index: number): T | null };

  interface ParentNode {
    readonly children: NodeListOf<Element>;
    readonly childElementCount: number;
    readonly firstElementChild: Element | null;
    readonly lastElementChild: Element | null;
    querySelector<E extends Element = Element>(selectors: string): E | null;
    querySelectorAll<E extends Element = Element>(selectors: string): NodeListOf<E>;
    getElementsByTagName(name: string): NodeListOf<Element>;
    getElementsByClassName(names: string): NodeListOf<Element>;
  }

  class Node {
    static readonly ELEMENT_NODE: 1;
    static readonly TEXT_NODE: 3;
    static readonly COMMENT_NODE: 8;
    static readonly DOCUMENT_NODE: 9;
    static readonly DOCUMENT_TYPE_NODE: 10;
    readonly nodeType: number;
    readonly nodeName: string;
    readonly nodeValue: string | null;
    /** 元素和文字节点是字符串；文档是 null。 */
    readonly textContent: string | null;
    readonly ownerDocument: Document | null;
    readonly parentNode: Node | null;
    readonly parentElement: Element | null;
    readonly childNodes: NodeListOf<ChildNode>;
    readonly firstChild: ChildNode | null;
    readonly lastChild: ChildNode | null;
    readonly previousSibling: ChildNode | null;
    readonly nextSibling: ChildNode | null;
    hasChildNodes(): boolean;
    contains(other: Node | null): boolean;
  }

  type ChildNode = Element | Text | Comment | DocumentType;

  class CharacterData extends Node {
    readonly data: string;
    readonly length: number;
    readonly textContent: string;
    readonly previousElementSibling: Element | null;
    readonly nextElementSibling: Element | null;
  }
  class Text extends CharacterData {}
  class Comment extends CharacterData {}
  class DocumentType extends Node {
    readonly name: string;
  }

  class Element extends Node implements ParentNode {
    readonly children: NodeListOf<Element>;
    readonly childElementCount: number;
    readonly firstElementChild: Element | null;
    readonly lastElementChild: Element | null;
    querySelector<E extends Element = Element>(selectors: string): E | null;
    querySelectorAll<E extends Element = Element>(selectors: string): NodeListOf<E>;
    getElementsByTagName(name: string): NodeListOf<Element>;
    getElementsByClassName(names: string): NodeListOf<Element>;

    readonly textContent: string;
    /** 大写的标签名，如 'TD'。 */
    readonly tagName: string;
    readonly localName: string;
    readonly id: string;
    readonly className: string;
    readonly classList: string[] & { readonly value: string; contains(token: string): boolean; item(index: number): string | null };
    readonly attributes: NodeListOf<{ readonly name: string; readonly value: string }>;
    readonly dataset: Record<string, string>;
    getAttribute(name: string): string | null;
    hasAttribute(name: string): boolean;
    getAttributeNames(): string[];
    hasAttributes(): boolean;
    /** 按标签猜出的「显示出来的文字」：块级元素和 <br> 换行，<p> 前后空一行，同行的格子用制表符隔开，空白折成一个。 */
    readonly innerText: string;
    readonly innerHTML: string;
    readonly outerHTML: string;
    readonly previousElementSibling: Element | null;
    readonly nextElementSibling: Element | null;
    matches(selectors: string): boolean;
    closest<E extends Element = Element>(selectors: string): E | null;

    // 常用元素的属性（不是这种元素时为空串或空）。
    /** 属性原文，不补全成完整地址。 */
    readonly href: string;
    /** 属性原文，不补全成完整地址。 */
    readonly src: string;
    /** 属性原文，不补全成完整地址。 */
    readonly action: string;
    /** 表单的 method，小写，默认 'get'。 */
    readonly method: string;
    readonly name: string;
    readonly title: string;
    readonly alt: string;
    readonly type: string;
    /** input、textarea、select、option、button 的值，规则与浏览器相同。 */
    readonly value: string;
    readonly checked: boolean;
    readonly selected: boolean;
    readonly disabled: boolean;
    /** a、option 的文字。 */
    readonly text: string;
    /** select 的选项。 */
    readonly options: NodeListOf<Element>;
    readonly selectedOptions: NodeListOf<Element>;
    readonly selectedIndex: number;
    /** table 的所有行（含 thead、tfoot），或 tbody/thead/tfoot 的行。 */
    readonly rows: NodeListOf<Element>;
    /** tr 的格子（td、th）。 */
    readonly cells: NodeListOf<Element>;
    readonly tHead: Element | null;
    readonly tFoot: Element | null;
    readonly tBodies: NodeListOf<Element>;
    readonly caption: Element | null;
  }

  type HTMLElement = Element;
  const HTMLElement: typeof Element;
  type HTMLFormElement = Element;
  type HTMLTableElement = Element;
  type HTMLTableRowElement = Element;
  type HTMLTableCellElement = Element;
  type HTMLAnchorElement = Element;
  type HTMLInputElement = Element;
  type HTMLSelectElement = Element;
  type HTMLOptionElement = Element;

  class Document extends Node implements ParentNode {
    readonly children: NodeListOf<Element>;
    readonly childElementCount: number;
    readonly firstElementChild: Element | null;
    readonly lastElementChild: Element | null;
    querySelector<E extends Element = Element>(selectors: string): E | null;
    querySelectorAll<E extends Element = Element>(selectors: string): NodeListOf<E>;
    getElementsByTagName(name: string): NodeListOf<Element>;
    getElementsByClassName(names: string): NodeListOf<Element>;
    getElementById(elementId: string): Element | null;
    readonly documentElement: Element | null;
    readonly head: Element | null;
    readonly body: Element | null;
    readonly doctype: DocumentType | null;
    /** <title> 的文字，空白折成一个。 */
    readonly title: string;
    readonly contentType: 'text/html';
    readonly characterSet: 'UTF-8';
    /** 解析出来的文档没有地址，总是 'about:blank'。 */
    readonly URL: string;
  }

}
