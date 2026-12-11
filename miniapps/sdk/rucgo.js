// RUCGo 迷你应用 SDK：能力层的封装。底下都是 rucgo.call('名字@版本', 参数)，
// 由运行时交给 App 的能力层办，返回 Promise。失败时 Promise 拒绝，错误带 code：
// not_signed_in、not_available、school_error、declined、denied、limited、retired、invalid、failed。
const call = (name, args) => globalThis.rucgo.call(name, args);

export const store = {
  get: (key) => call('store.get@1', { key }),
  set: (key, value) => call('store.set@1', { key, value }),
  delete: (key) => call('store.delete@1', { key }),
  keys: () => call('store.keys@1'),
};

// actions：通知上的按钮 [{ id, label }]，最多三个。点了会打开应用，id 交给 onNotificationAction。
export const notify = {
  send: (title, body, key, actions) => call('notify.send@1', { title, body, key, actions }),
  pin: (key, title, body, actions) => call('notify.pin@1', { key, title, body, actions }),
  schedule: (key, at, title, body, actions) =>
    call('notify.schedule@1', { key, at: at instanceof Date ? at.toISOString() : at, title, body, actions }),
  cancel: (key) => call('notify.cancel@1', { key }),
};

/** 注册通知按钮的处理，返回注销函数。注册之前点的按钮会排着，注册时补交。 */
export const onNotificationAction = (fn) => globalThis.rucgo.onNotificationAction(fn);

export const sms = {
  list: ({ since, contains, limit } = {}) =>
    call('device.sms.list@1', { since: since instanceof Date ? since.toISOString() : since, contains, limit }),
};

export const clipboard = {
  write: (text) => call('device.clipboard.write@1', { text }),
};

export const places = {
  search: (query, limit) => call('places.search@1', { query, limit }),
};
