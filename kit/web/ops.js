// 共享并发写锁与运维动作枢纽：页面与全局命令面板共用同一套锁和校验，防止并发冲突或状态失步
import { api, ApiError, providerUpdateResult } from './core.js';

export const writes = { kernel: null, subscription: null, closingAll: false, connections: new Set() };
const listeners = new Set();

export function notify(slot, phase = 'done') {
  for (const item of [...listeners]) {
    if (!item.alive()) {
      listeners.delete(item);
      continue;
    }
    try { item.fn(slot, phase); } catch { /* 单个订阅者异常不影响其他视图 */ }
  }
}

export function onExternalWrite(alive, fn) {
  for (const old of [...listeners]) {
    if (!old.alive()) listeners.delete(old);
  }
  const item = { alive, fn };
  listeners.add(item);
  return () => listeners.delete(item);
}

export async function exclusive(slot, fn) {
  if (writes[slot]) throw new Error('上一个操作还没结束，请稍候');
  let release;
  writes[slot] = new Promise((resolve) => { release = resolve; });
  try {
    return await fn();
  } finally {
    writes[slot] = null;
    release();
    notify(slot);
  }
}

export function setProxySwitch(body) {
  return exclusive('kernel', () => api('POST', '/api/switch', body));
}

export function selectGroup(group, name) {
  return exclusive('kernel', async () => {
    let r;
    try {
      r = await api('POST', '/api/groups/select', { group, name }, 200);
    } catch (e) {
      throw new ApiError(e.code, e.message + '，请刷新列表核实节点状态');
    }
    const selected = Array.isArray(r.groups) && r.groups.find((g) => g?.name === group);
    if (r.ok === false || selected?.type !== 'select' || selected.now !== name
        || !Array.isArray(selected.members) || !selected.members.some((m) => m?.name === name)) {
      throw new ApiError('bad_response', '返回状态不明确，请刷新列表核实节点状态');
    }
    return r;
  });
}

export function testNodes(body = {}) {
  return exclusive('kernel', () => api('POST', '/api/test', body));
}

export function importPayload(body) {
  return exclusive('subscription', () => api('POST', '/api/import', body));
}

export function reloadKernel() {
  return exclusive('kernel', async () => {
    const r = await api('POST', '/api/kernel/reload');
    if (r?.ok !== true || typeof r.version !== 'string') {
      throw new ApiError('bad_response', '返回状态不明确，请刷新内核状态核实');
    }
    return r;
  });
}

export function flushFakeIp() {
  return exclusive('kernel', async () => {
    const r = await api('POST', '/api/kernel/flush-fakeip');
    if (r?.ok !== true) {
      throw new ApiError('bad_response', '返回状态不明确，请刷新内核状态核实');
    }
    return r;
  });
}

export function setAllowLan(checked) {
  return exclusive('kernel', async () => {
    const r = await api('PATCH', '/api/kernel', { allow_lan: !!checked });
    if (r?.ok !== true || r.allow_lan !== !!checked) {
      throw new ApiError('bad_response', '返回状态不明确，请刷新内核状态核实');
    }
    return r;
  });
}

export function updateRuleProviders(name) {
  return exclusive('kernel', async () => {
    const r = await api('POST', '/api/providers/rules/update', name === undefined ? {} : { name });
    return providerUpdateResult(r, name ? '规则集「' + name + '」' : '规则集');
  });
}

export function updateSubscriptions(name) {
  return exclusive('subscription', async () => {
    const r = await api('POST', '/api/subscriptions/update', name ? { name } : {});
    return providerUpdateResult(r, name ? '订阅「' + name + '」' : '订阅');
  });
}

export async function closeConnection(id) {
  const clean = typeof id === 'string' ? id.trim() : '';
  if (!clean) throw new Error('缺少连接 ID，无法单独断开');
  if (writes.closingAll || writes.connections.has(clean)) throw new Error('上一个连接操作还没结束，请稍候');
  writes.connections.add(clean);
  notify('connections', 'start');
  try {
    const r = await api('DELETE', '/api/connections?id=' + encodeURIComponent(clean));
    if (r?.ok !== true || r.closed !== 'one' || r.id !== clean) {
      throw new ApiError('bad_response', '返回状态不明确，请刷新列表核实');
    }
    return r;
  } finally {
    writes.connections.delete(clean);
    notify('connections');
  }
}

export async function closeAllConnections() {
  if (writes.closingAll || writes.connections.size) throw new Error('上一个连接操作还没结束，请稍候');
  writes.closingAll = true;
  notify('connections', 'start');
  try {
    const r = await api('DELETE', '/api/connections');
    if (r?.ok !== true || r.closed !== 'all') {
      throw new ApiError('bad_response', '返回状态不明确，请刷新列表核实');
    }
    return r;
  } finally {
    writes.closingAll = false;
    notify('connections');
  }
}
