// 取快递里不碰界面和能力的部分，单独放着好测。

/** 忘了点「已取」的：过了截止时间一天，或没有截止时间放了 7 天，收进历史。 */
export function archiveStale(list, now = new Date()) {
  let changed = false;
  const next = list.map((p) => {
    if (p.status !== 'todo') return p;
    const limit = p.deadline ? new Date(p.deadline).getTime() + 86400e3 : new Date(p.arrivedAt).getTime() + 7 * 86400e3;
    if (now.getTime() < limit) return p;
    changed = true;
    return { ...p, status: 'stale', doneAt: new Date(limit).toISOString() };
  });
  return changed ? next : list;
}

/** 通知按钮：一件就「已取」；几件一起放在通知里，就「都取了」（多半一趟取完）。 */
export function pinActions(todo) {
  if (todo.length === 1) return [{ id: 'done:' + todo[0].id, label: '已取' }];
  return [{ id: 'done:all', label: '都取了' }];
}

/** 按通知按钮的编号改清单。 */
export function applyAction(list, id, now = new Date()) {
  if (!id.startsWith('done:')) return list;
  const target = id.slice(5);
  const doneAt = now.toISOString();
  return list.map((p) => p.status === 'todo' && (target === 'all' || p.id === target) ? { ...p, status: 'done', doneAt } : p);
}
