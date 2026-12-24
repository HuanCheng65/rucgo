# SDK 索引

## rucgo（数据、能力、页面，源码 /sdk/rucgo.ts）

- state<T extends object>(initial: T | (() => T)): T  // 不存盘的状态，深层响应式：直接改（s.text = v、s.list.push(x)），读过它的组件、通知自动更新
- computed<T>(fn: () => T): () => T  // 从别的数据算出来的值，算过一次就记住，用到的数据变了才重算
- errorMessage(e: unknown): string  // 能力失败时给人看的那句话
- resource<T>(load: () => Promise<T>): Resource<T>  // 异步取数据：const grades = resource(() => academic.grades(term.id))
- effect(fn: () => void | (() => void)): void  // 读到的数据变了就再跑一次 fn
- now(unit?: ClockUnit): Date  // 此刻的时间：到了下一 unit（默认 day），用到它的地方（组件、磁贴、通知）自动重算
- open<P extends object, R = unknown>(page: Component<P>, ...props: {} extends P ? [(P | undefined)?] : [P]): Promise<R | undefined>  // 压一页上去：open(Settings)、open(Detail, { id })
- sheet<P extends object, R = unknown>(page: Component<P>, ...props: {} extends P ? [(P | undefined)?] : [P]): Promise<R | undefined>  // 从底部弹出一个面板，里面是一个 Page（它的 title 是面板标题）
- confirm(options: { title?: string | undefined; message: string; action: string; cancel?: string | undefined; destructive?: boolean | undefined; }): Promise<boolean>  // 确认框：做不能撤回的事之前问一句
- notice(options: { title?: string | undefined; message: string; close?: string | undefined; }): Promise<void>  // 提示框：用户必须读到的结果，一个按钮关上（默认「好」）
- toast(text: string, options?: { action: string; onAction: () => void; } | undefined): void  // 底部一句话：做完一件事的回应（「已复制」「已删除」），几秒后自己收起
- permission(name: PermissionName): PermissionState  // 一项权限的状态，用户在别处改了也会跟着变
- tool<I = undefined>(options: { describe: string; input?: Schema<I> | undefined; }, run: (input: I) => unknown): Tool<I>
- stored<T extends object>(key: string, initial: T, options?: StoredOptions<T>): T  // 存在本机的数据
- on<K extends keyof Events>(kind: K, filter: K extends 'sms' ? SmsFilter : (K extends 'mail' ? MailFilter : EventFilter<Events[K]>) | null, handle: (event: Events…  // 有新的 kind 事件（满足 filter 的）时调 handle，每条至少一次、按发生的先后
- history(name: ReadingName, { days }?: { days?: number | undefined; }): Promise<{ at: string; value: number; }[]>  // 最近 days 天（默认 30，最多 180）的读数，按时间排
- channels(spec: Record<string, { name: string; kind: ChannelKind; }>): void  // 声明这个应用的通知渠道
- notifications(fn: () => Maybe<NotificationSpec>[]): void  // 通知栏此刻该有的通知
- every(minutes: number, run: () => unknown): void  // 隔 minutes 分钟跑一次 run（比如去学校系统看一眼）
- runNow(): Promise<void>  // 马上跑一遍 every 的任务（比如用户下拉刷新），不等间隔
- settings(page: Component<{}>): void  // 这个应用的设置页
- tile(fn: (size: TileSize) => RucElement | null): void  // 「今天」页上这个应用的磁贴
- view<T>(get: () => T, options: { describe: string; type: Schema<T>; card?: Card<T> | undefined; }): View<T>
- action<I, R = void>(options: { describe: string; input: Schema<I>; output: Schema<R>; consequence?: 'local' | 'write' | undefined; always?: boolean | undefined; card…
- remoteApp(id: string): { view<T extends object>(name: string): T; action<I, R = void>(name: string): (input: I) => Promise<R>; }  // 别的应用（`import … from 'app:parcels'` 由打包工具换成这个）
- Original(props?: { flex?: number | undefined; children?: Child; }): RucElement  // wrap 里的原组件：放在哪里，App 原来的样子就画在哪里
- wrap<K extends keyof WrapPoints & string>(point: K, fn: (props: WrapPoints[K], Original: OriginalOf<K>) => Drawn): void  // 改 App 里的一个组件（point）：交回新的样子，<Original /> 是原来的样子
- after<K extends keyof Services>(name: K, fn: (result: Services[K][1], args: Services[K][0]) => Services[K][1] | Promise<Services[K][1]>): void  // App 的服务给出结果之后，改它再交出去：fn(结果, 参数) 返回改过的结果
- provide<K extends keyof Lists>(name: K, fn: (args: Lists[K][0]) => Lists[K][1][] | Promise<Lists[K][1][]>): void  // 往 App 的列表里加这个应用自己的几项：fn(参数) 返回全部要列的，用到的 stored 变了会重算，不再返回的就从列表里 消失
- before<K extends Exclude<keyof Services, keyof Lists>>(name: K, fn: (args: Services[K][0]) => Services[K][0] | Promise<Services[K][0]>): void  // App 的服务开始做之前，改它的参数：fn(参数) 返回改过的参数
- replace(id: keyof Replaceable): void  // 整个代替 App 自带的一项（能代替的见 points.ts 的 Replaceable）：启用这个应用以后，自带的那一套都不再起作用， 要它做的事由这个应用用 action、after、wrap 补上
- skill(options: { name: string; description: string; body: string; }): void  // 给 Remi 一份做法说明：某类事该按什么步骤做、要注意什么
- stop(reason: string, options?: { canContinue?: boolean | undefined; }): never  // 在 before 里拦下这件事，reason 给用户看
- s.string(describe?: string | undefined): Schema<string>
- s.number(describe?: string | undefined): Schema<number>
- s.boolean(describe?: string | undefined): Schema<boolean>
- s.date(describe?: string | undefined): Schema<Date>
- s.oneOf<const C extends readonly string[]>(...choices: C): Schema<C[number]>  // 几个文字选一个：s.oneOf('快递', '外卖', '其他')
- s.object<F extends Record<string, Schema<any>>>(fields: F): Schema<{ [K in keyof F]: Infer<F[K]>; }>
- s.list<F extends Record<string, Schema<any>> | Schema<any>>(item: F): Schema<(F extends Schema<infer T> ? T : { [K in keyof F]: Infer<F[K]>; })[]>
- __refusal(message: string | null): PermissionState | null
- back(): void  // 退回上一页（关上面板）
- close(value?: unknown): void  // 关上这一页或面板，把 value 交给 open / sheet 的调用处
- store.get(key: string): Promise<unknown>
- store.set(key: string, value: unknown): Promise<void>
- store.delete(key: string): Promise<void>
- store.keys(): Promise<string[]>
files：这个应用自己的文件夹，存在本机
- files.list(folder?: string | undefined): Promise<FileEntry[]>
- files.read(path: string): Promise<string | null>  // 读文字
- files.readBytes(path: string): Promise<Uint8Array<ArrayBufferLike> | null>
- files.write(path: string, content: string | Uint8Array<ArrayBufferLike>): Promise<void>  // 写一个文件，已有的整个换掉
- files.remove(path: string): Promise<void>  // 删掉一个文件或整个文件夹
- files.search(query: string, options?: { folder?: string | undefined; limit?: number | undefined; }): Promise<{ path: string; line: number; text: string; }[]>  // 找字：几个词用空格分开，要同时出现在一行里
notify：立即、常驻、定时的通知
- notify.send(title: string, body?: string | undefined, key?: string | undefined, actions?: NotifyButton[] | undefined, channel?: ChannelRef | undefined): Promise<void>
- notify.pin(key: string, title: string, body?: string | undefined, actions?: NotifyButton[] | undefined, channel?: ChannelRef | undefined): Promise<void>
- notify.schedule(key: string, at: Date, title: string, body?: string | undefined, actions?: NotifyButton[] | undefined, channel?: ChannelRef | undefined): Promise<void>
- notify.cancel(key: string): Promise<void>
- clipboard.write(text: string): Promise<void>
- openPage(to: AppPage, params?: Record<string, unknown> | undefined): Promise<void>  // 打开 RUCGo 的一个页面（要声明 pages）
- media.pick(options?: { limit?: number | undefined; camera?: boolean | undefined; }): Promise<Picked[]>  // 让用户从相册选图（limit 最多几张，默认 1，最多 9）或拍一张（camera: true）
- media.delete(id: string): Promise<boolean>  // 删掉选过的一张图
- image(ref: string | Picked): ImageRef
- ai(strings: TemplateStringsArray, ...values: unknown[]): Ask<string>  // 调用户在 Remi 设置里配的模型（要在 app.json 的 permissions 写 ai）
- places.search(query: string, limit?: number | undefined): Promise<Place[]>
location：用户此刻在哪（permissions 写 location）
- location.here(): Promise<{ onCampus: boolean; place: NearbyPlace | null; nearby: NearbyPlace[]; precise: boolean; }>  // 在哪栋楼附近
- location.distance(to: string): Promise<{ place: { id: string; name: string; category: string; }; meters: number; minutes: number; } | null>  // 离校内一处多远、步行约几分钟
- location.coordinates(): Promise<{ lng: number; lat: number; accuracy: number; }>  // 坐标（GCJ-02），accuracy 是误差半径（米）
conversations：用户与 Remi 以前的对话，只能读
- conversations.list(options?: { limit?: number | undefined; }): Promise<Conversation[]>  // 各段对话，最近的在前
- conversations.read(id: string): Promise<Exchange[]>  // 一段对话里的各问各答，按先后
- conversations.search(query: string, options?: { limit?: number | undefined; }): Promise<Exchange[]>  // 几个词用空格分开，要出现在同一问里
spaces：成长空间（学生社区宿舍楼里的研讨室、活动室）
- spaces.rooms(): Promise<Room[]>
- spaces.slots(room: number, { from, days }?: { from?: string | undefined; days?: number | undefined; }): Promise<Slot[]>  // 从 from（YYYY-MM-DD，默认今天）起 days 天（默认 7，最多 14）
- spaces.book(room: number, date: string, times: number[]): Promise<BookResult>  // 约之前 App 会问用户
- spaces.cancel(id: number): Promise<void>  // 取消一条预约（id 来自 mine，cancellable 为 true 的才能取消）
- spaces.mine(): Promise<MyBooking[]>
me：当前身份
- me.profile(): Promise<Profile>
calendar：门户日程（课、考试、会议、个人日程）
- calendar.events({ from, days }?: { from?: string | undefined; days?: number | undefined; }): Promise<CalendarEvent[]>  // 从 from（默认今天）起 days 天（默认 7，最多 31）
agenda：RUCGo 的日程页：课、考试、预约、校历、用户自己添加的
- agenda.events({ from, days }?: { from?: string | undefined; days?: number | undefined; }): Promise<{ events: AgendaItem[]; failed: string[]; }>  // 从 from（YYYY-MM-DD，默认今天）起 days 天（默认 7，最多 31）
- agenda.add(event: EventDraft): Promise<string>  // 返回新的一条的 id，要改、要移除就存下来
- agenda.update(id: string, changes: Partial<EventDraft>): Promise<void>  // 没给的不改
- agenda.remove(id: string): Promise<void>
todos：RUCGo 的待办页，要交的作业也在里面
- todos.list({ done }?: { done?: boolean | undefined; }): Promise<{ todos: TodoItem[]; failed: string[]; }>  // 默认只给没做完的，按截止排
- todos.add(todo: TodoDraft): Promise<string>  // 返回新的一件的 id，要改、要移除就存下来
- todos.update(id: string, changes: Partial<TodoDraft>): Promise<void>  // 没给的不改，due 给 null 是去掉截止
- todos.complete(id: string, done?: boolean): Promise<void>  // done 给 false 是恢复成没做完
- todos.remove(id: string): Promise<void>
academic：课表、考试（permissions 写 schedule），成绩、培养方案（写 grades），空教室、全校开课（scopes 写 academic:read）
- academic.exams(): Promise<Exam[]>  // 本科生本学期的考试
- academic.grades(): Promise<{ gpa: number | null; courses: Grade[]; }>  // gpa 只有本科给
- academic.progress(): Promise<ProgramProgress>  // 研究生培养方案学分进度
- academic.courses(keyword: string, { term, page }?: { term?: string | undefined; page?: number | undefined; }): Promise<{ term: string; total: number; courses: CourseOffering[]…  // 按课名、课号查全校开课
- academic.timetable(term?: string | undefined): Promise<Timetable>  // 自己的课表
- academic.freeRooms({ date, period, building }?: { date?: string | undefined; period?: number | undefined; building?: string | undefined; }): Promise<FreeRooms>  // 空闲教室
card：校园卡与宿舍电费
- card.account(): Promise<CardAccount>
- card.trades(month?: string | undefined): Promise<Trade[]>
- card.bills(month?: string | undefined): Promise<{ total: number; items: { category: string; amount: number; }[]; }>
- card.dorm(): Promise<Dorm>
- card.loss(): Promise<{ lost: boolean; status: string; }>  // 有没有挂失，status 是学校给的原文
- card.reportLoss(): Promise<void>  // 挂失
- card.cancelLoss(): Promise<void>  // 解挂
finance：缴费与发放
- finance.records(): Promise<{ fees: { year: number; item: string; due: number; paid: number; owed: number; }[]; payouts: { year: number; month: number; name: string; category:…
bookings：图书馆、教室等预约平台（成长空间见 spaces）
- bookings.mine(): Promise<Reservation[]>
- bookings.venues(): Promise<Venue[]>
- bookings.types(venue: string): Promise<{ id: string; name: string; }[]>
- bookings.dates(type: string): Promise<string[]>  // 现在能约哪几天
- bookings.rooms(type: string, date?: string | undefined): Promise<BookableRoom[]>  // date 默认今天
- bookings.form(room: string, date?: string | undefined): Promise<BookingForm>
- bookings.book(b: { room: string; date: string; from: string; to: string; purpose: string; participants?: string[] | undefined; extras?: Record<string, string> | undefined; …  // 预约
- bookings.cancel(id: string): Promise<void>  // 取消（id 来自 mine，active 为 true 的才能取消）
crowd：体育馆、食堂此刻的人数
- crowd.sports(): Promise<{ site: string; venue: string; inside: number | null; today: number | null; }[]>
- crowd.canteens(campus?: 'zhongguancun' | 'tongzhou'): Promise<{ updatedAt: string; places: { name: string; current: number; peak: number; crowding: Crowding; }[]; }>
activities：校园活动
- activities.upcoming(): Promise<Activity[]>
- activities.joined(limit?: number | undefined): Promise<{ id: number; name: string; begin: string; end: string; location: string; }[]>  // 参加过的，从晚到早，limit 默认 20、最多 50
- activities.registration(id: number): Promise<{ canRegister: boolean; canCancel: boolean; label: string; note: string; }>  // 现在能不能报名、能不能取消
- activities.register(id: number): Promise<{ message: string; }>  // 报名，用学务中心登记的手机号
- activities.cancel(id: number): Promise<{ message: string; }>  // 取消报名
hall：办事大厅
- hall.search(keyword: string, limit?: number | undefined): Promise<{ id: number; name: string; departments: string[]; online: boolean; }[]>  // online 为 false 的只能线下或扫码办理
- hall.applications(): Promise<{ id: number; name: string; ongoing: boolean; status: string; node: string | null; created: string; finished: string | null; revocable: boolean; }[…
- hall.revoke(id: number): Promise<void>  // 撤回一条申请（revocable 为 true 的）
repair：报修：network 网络、card 校园卡、billing 网费
- repair.form(kind: RepairKind): Promise<RepairForm>  // 这张表要填什么
- repair.submit(kind: RepairKind, values: Record<string, string | string[]>): Promise<void>  // 提交，提交后不能撤回
- repair.tickets(): Promise<{ id: string; kind: 'card' | 'network' | 'billing'; formNo: string; state: 'done' | 'processing' | 'returned' | 'canceled'; created: string; }[]>
visitors：替访客预约入校
- visitors.options(campus?: string | undefined): Promise<VisitorOptions>
- visitors.past(): Promise<{ id: string; name: string; phone: string; idNumber: string; }[]>  // 以前约过的访客，phone、idNumber 只有末四位
- visitors.book(b: { campus?: string | undefined; dates: string[]; gates: string[]; visitors: Visitor[]; purpose: string; purposeDetail?: string | undefined; approvers?: stri…  // 预约
- visitors.cancel(id: string): Promise<void>  // 取消，同一次提交的几天、几位一起取消
- visitors.bookings(): Promise<{ id: string; name: string; purpose: string; start: string; end: string; status: string; campus: string; gates: string; }[]>
evaluation：期末评教
- evaluation.batches(): Promise<{ id: string; name: string; start: string; end: string; open: boolean; supported: boolean; distinctRequired: boolean; }[]>  // distinctRequired 为 true 的，一门课各题不能都选同一档
- evaluation.courses(batch: string): Promise<{ id: string; name: string; teacher: string; className: string; saved: boolean; submitted: boolean; score: string | null; }[]>
- evaluation.form(batch: string, course: string): Promise<{ intro: string; fullScore: number; questions: EvaluationQuestion[]; answers: EvaluationAnswers | null; }>
- evaluation.save(batch: string, items: { course: string; answers: EvaluationAnswers; }[]): Promise<{ saved: string[]; }>  // 保存几门课的评价，一起问用户一次
- evaluation.submit(batch: string, courses: string[]): Promise<{ submitted: string[]; }>  // 提交几门已保存的评价，提交后不能再改
notices：门户通知公告
- notices.search(keyword?: string | undefined, limit?: number | undefined): Promise<NoticeItem[]>
- notices.get(id: number): Promise<{ id: number; title: string; org: string; publishedAt: string; text: string; attachments: { name: string; url: string; }[]; }>  // 全文，text 是去掉排版的正文
- days.since(d: DateLike): number  // 从 d 到现在过了几天（带小数）
- days.from(d: DateLike, now?: Date): number  // d 是今天之后第几天：今天 0、明天 1、昨天 -1
- days.due(d: DateLike | null | undefined, now?: Date): string | null  // 截止时间写给人看：今天 18:00 前、明天前、12月13日前、已过期
- days.at(d: DateLike, hhmm: string): Date  // d 那天的某个钟点：days.at(deadline, '18:00')
format：数、钱、日期写给人看，按 RUCGo 的写法（金额 ¥4.30、千分位、日期 12月13日 18:00、周三）
- format.money(yuan: number, { sign }?: { sign?: boolean | undefined; }): string  // 金额（元）：12.5 → ¥12.50，1234 → ¥1,234.00，-16.8 → -¥16.80
- format.number(n: number, digits?: number): string  // 数：千分位，最多 digits 位小数（默认 2），末尾的 0 去掉
- format.percent(ratio: number, digits?: number): string  // 比例写成百分数：0.62 → 62%，digits 是小数位（默认 0）
- format.date(d: DateLike, now?: Date): string  // 日期：12月13日
- format.time(d: DateLike, now?: Date): string  // 日期加钟点：今天 18:00、明天 08:30、昨天 21:10、12月13日 18:00
- format.clock(d: DateLike): string  // 钟点：18:00
- format.weekday(d: DateLike): string  // 星期：周三
- by<T>(key: (x: T) => string | number | Date | null | undefined): (a: T, b: T) => number  // 排序用：list.sort(by((p) => p.deadline))
- sms.on(filter: SmsFilter, handle: (sms: Sms) => void): void  // 收到符合条件的短信时调 handle，每条只调一次（以后不会再交同一条）
- sms.error: ErrorCode | null  // 上次读短信的情况：用户没有允许是 'not_permitted'，手机系统没给短信权限是 'declined'，设备读不了是 'not_available'
- sms.list({ since, contains, limit }?: { since?: Date | undefined; contains?: string[] | undefined; limit?: number | undefined; }): Promise<Sms[]>
mail：用户在 RUCGo 里添加的邮箱，只有收件箱里的
- mail.list(options?: MailFilter & { unread?: boolean | undefined; days?: number | undefined; limit?: number | undefined; }): Promise<{ mails: Mail[]; failed: string[]; }>  // 新的在前
- mail.get(id: string): Promise<MailContent>  // 读正文
- mail.mark(ids: string | string[], changes: { read?: boolean | undefined; starred?: boolean | undefined; }): Promise<MailTidied>  // 标为已读或未读、加或去掉星标，没给的不动
- mail.archive(ids: string | string[]): Promise<MailTidied>  // 移到「归档」，邮箱里没有这个文件夹的先建一个
- mail.move(ids: string | string[], folder: string): Promise<MailTidied>  // 移到用户自己的文件夹，folder 是 folders() 给的 id，要和邮件在同一个邮箱
- mail.trash(ids: string | string[]): Promise<MailTidied>  // 移到「已删除」，邮箱里没有这个文件夹的先建一个
- mail.folders(): Promise<{ id: string; name: string; mailbox: string; }[]>  // 能移过去的文件夹

## rucgo/ui（界面组件，源码 /sdk/ui.ts）

- Page({ actions, children, onRefresh, footer, ...props }: PageProps): RucElement  // 一页
- Section({ empty, onMove, children, ...props }: SectionProps): RucElement | null  // 分组卡片，里面放 Row、Field、Toggle 等
- Row(props: RowProps): RucElement  // 列表里的一行
- Field(props: FieldProps): RucElement  // 表单里的一项，放在 Section 里，名字在左
- Choice({ options, ...props }: ChoiceProps): RucElement  // 从几项里选一项，或选几项（multiple）：一项一行，选中的右边打勾
- Segmented({ options, ...props }: SegmentedProps): RucElement  // 分段控件：同一样东西的几种看法之间切换（「借阅中 / 历史」「日 / 周 / 月」），放在页面 上方
- Chips({ options, ...props }: ChipsProps): RucElement  // 一排筛选标签：按条件筛下面那一个列表，可单选或多选（multiple）
- Button({ children, ...props }: ButtonProps): RucElement
- Loaded<T>({ value, children }: { value: Resource<T>; children: (data: T) => Child; }): RucElement  // resource 取来的数据：加载中显示转圈，出错显示原因和「重试」，有数据就交给 children
- Canvas({ height, label, children }: { height: number; label?: string | undefined; children?: Child | ((size: CanvasSize) => Child); }): RucElement  // 画布
- List<T>({ items, children, more, flex }: ListProps<T>): RucElement  // 清单：放得下几行列几行，放不下时最后一行换成 more(n)
- clock: Derived<number>  // 一直在走的秒数，从界面打开时算起
- Derived: typeof Derived  // 算出来的会动的数（或颜色、文字）：跟着它的来源变，自己不能设
- follow(value: number, move?: Move | undefined): MotionValue  // 跟着一个普通的数：value 变了就动过去，不直接跳
- frame<A extends Record<string, Num>, R extends number | string>(inputs: A, fn: (values: { [K in keyof A]: number; }) => R): Derived<R extends number ? number : stri…  // 自己写每一帧怎么算
- loop(seconds: number): Derived<number>  // 每 seconds 秒从 0 走到 1，反复：loop(2).map([0, 0.5, 1], [1, 1.1, 1]) 是一呼一吸
- motion(initial: number): MotionValue  // 建一个会动的数，initial 是一开始的值
- MotionValue: typeof MotionValue  // 会动的数，由 motion() 建
- Search(props: SearchProps): RucElement | null  // 搜索框
- Tabs(props: TabsProps): RucElement | null  // 底部标签栏：应用有几个并列的功能（「借阅 / 检索 / 收藏」）时，各占一格，切换时换掉 上面那一页
- Loading(props: {}): RucElement | null  // 进度未知的等待：一个转圈，等得久（300 毫秒以上）才出来
- Link(props: LinkProps): RucElement  // 点了打开下一页的一行，行尾有 ›，和 App 设置里的一样
- Toggle(props: { label: string; detail?: string | undefined; value: boolean; onChange: (v: boolean) => void; }): RucElement | null
- Slider(props: { label: string; value: number; min?: number | undefined; max?: number | undefined; step?: number | undefined; unit?: string | undefined; onChange: (v:…
- Stat(props: { value: string | number; label?: string | undefined; unit?: string | undefined; delta?: number | undefined; caption?: string | undefined; }): RucEleme…
- Progress(props: { label?: string | undefined; value: number; max?: number | undefined; }): RucElement | null
- Checklist(props: { items: (string | Option<string>)[]; value: string[]; onChange: (v: string[]) => void; }): RucElement | null
- Chart(props: { kind?: 'bar' | 'line' | undefined; data?: ChartPoint[] | undefined; series?: { name: string; tone?: Tone | undefined; data: ChartPoint[]; }[] | undef…  // 柱状图或折线图
- Ring(props: { value?: number | undefined; max?: number | undefined; tone?: Tone | undefined; segments?: { value: number; tone?: Tone | undefined; }[] | undefined; …  // 环：从正上方顺时针
- Badge(props: { text: string; tone?: 'secondary' | 'positive' | 'warning' | 'accent' | undefined; }): RucElement | null
- Message(props: { kind?: 'empty' | 'error' | 'info' | undefined; text: string; detail?: string | undefined; icon?: IconName | undefined; actionLabel?: string | undefin…
- Menu(props: { items: MenuItem[]; }): RucElement | null  // 「⋯」按钮，点开一列短操作
- IconButton(props: { icon: IconName; label: string; onPress: Press; }): RucElement | null  // 图标按钮：放在行里、卡片里的小圆钮
- LoadMore(props: { hasMore: boolean; busy?: boolean | undefined; label?: string | undefined; onPress: Press; }): RucElement | null  // 列表下面的「加载更多」：分页取的结果（搜索结果）还有下一页时显示
- AskRemi(props: { prompt: string; label?: string | undefined; context?: unknown; }): RucElement | null
- Stack(props: { dir?: 'row' | 'column' | undefined; gap?: Gap | undefined; pad?: Gap | undefined; align?: 'start' | 'center' | 'end' | 'stretch' | 'baseline' | undef…
- Grid(props: { columns: number; gap?: Gap | undefined; children?: Child; }): RucElement | null
- Box(props: { bg?: Tone | undefined; radius?: Radius | undefined; pad?: Gap | undefined; gap?: Gap | undefined; onPress?: Press | undefined; children?: Child; }): …
- Text(props: { text?: string | number | Derived<number> | Derived<string> | null | undefined; role?: TextRole | undefined; tone?: Tone | undefined; numeric?: boolea…
- Icon(props: { name: IconName; size?: number | undefined; tone?: Tone | undefined; }): RucElement | null
- Image(props: { src: string; height?: number | undefined; radius?: Radius | undefined; }): RucElement | null
- Spacer(props: { size?: Gap | undefined; }): RucElement | null
- Scroll(props: { dir?: 'row' | 'column' | undefined; gap?: Gap | undefined; scroll?: MotionValue | undefined; children?: Child; }): RucElement | null
- Gesture(props: { onTap?: Press | undefined; onDoubleTap?: Press | undefined; onLongPress?: Press | undefined; onSwipe?: ((dir: 'left' | 'right' | 'up' | 'down') => vo…  // 手势
- Motion(props: Moving & { from?: { x?: number | undefined; y?: number | undefined; scale?: number | undefined; scaleX?: number | undefined; scaleY?: number | undefine…  // 里面的东西怎么动
- Layers(props: { align?: 'center' | 'stretch' | 'left' | 'right' | 'top' | 'bottom' | undefined; height?: number | undefined; children?: Child; }): RucElement | null  // 叠着放，后写的在上面
- Rect(props: Outlined & { x: Num; y: Num; w: Num; h: Num; radius?: Num | Radius | undefined; }): RucElement | null  // 矩形
- Circle(props: Outlined & { cx: Num; cy: Num; r: Num; }): RucElement | null  // 圆，cx/cy 是圆心
- Segment(props: Shape & { x1: Num; y1: Num; x2: Num; y2: Num; width?: Num | undefined; dash?: number | boolean | undefined; }): RucElement | null  // 线段
- Path(props: Outlined & { d: string | Derived<string>; }): RucElement | null  // SVG 路径，d 认 M L H V C S Q T A Z
- Label(props: Shape & { x: Num; y: Num; text: string | number | Derived<number> | Derived<string>; role?: TextRole | undefined; align?: 'start' | 'center' | 'end' | …  // 一段字
- Picture(props: Shape & { x: Num; y: Num; w: Num; h: Num; src: string; radius?: Num | Radius | undefined; }): RucElement | null  // 图片，铺满给的框
- VirtualList<T>(props: { items: T[]; renderItem: (item: T, i: number) => RucElement; }): RucElement  // 长列表：只画屏幕附近的行
- Tile(props: TileProps): RucElement | null  // 磁贴的根
- Line(props: { title: string; meta?: string | null | undefined; value?: string | null | undefined; }): RucElement | null  // 清单里的一行
