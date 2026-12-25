// 共享并发写锁与运维动作枢纽：页面与全局命令面板共用同一套锁和校验，防止并发冲突或状态失步
import { api, ApiError, providerUpdateResult } from './core.js';

export const writes = { kernel: null, subscription: null, connections: new Set() };
const listeners = new Set();

export function notify(slot) {
  for (const item of [...listeners]) {
    if (!item.alive()) {
      listeners.delete(item);
      continue;
    }
    try { item.fn(slot); } catch { /* 单个订阅者异常不影响其他视图 */ }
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

export async function trackConnectionWrite(fn) {
  let release;
  const pending = new Promise((resolve) => { release = resolve; });
  writes.connections.add(pending);
  try {
    return await fn();
  } finally {
    writes.connections.delete(pending);
    release();
    notify('connections');
  }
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

export function closeConnection(id) {
  const clean = typeof id === 'string' ? id.trim() : '';
  if (!clean) throw new Error('缺少连接 ID，无法单独断开');
  return trackConnectionWrite(async () => {
    const r = await api('DELETE', '/api/connections?id=' + encodeURIComponent(clean));
    if (r?.ok !== true || r.closed !== 'one' || r.id !== clean) {
      throw new ApiError('bad_response', '返回状态不明确，请刷新列表核实');
    }
    return r;
  });
}

export function closeAllConnections() {
  if (writes.connections.size > 0) throw new Error('上一个连接操作还没结束，请稍候');
  return trackConnectionWrite(async () => {
    const r = await api('DELETE', '/api/connections');
    if (r?.ok !== true || r.closed !== 'all') {
      throw new ApiError('bad_response', '返回状态不明确，请刷新列表核实');
    }
    return r;
  });
}
