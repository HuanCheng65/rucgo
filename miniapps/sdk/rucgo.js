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

export const notify = {
  send: (title, body, key) => call('notify.send@1', { title, body, key }),
  pin: (key, title, body) => call('notify.pin@1', { key, title, body }),
  schedule: (key, at, title, body) => call('notify.schedule@1', { key, at: at instanceof Date ? at.toISOString() : at, title, body }),
  cancel: (key) => call('notify.cancel@1', { key }),
};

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
