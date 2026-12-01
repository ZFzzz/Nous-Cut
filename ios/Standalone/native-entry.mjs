// Shared editing logic runs in JavaScriptCore, with no document or web view.
globalThis.window = globalThis;
globalThis.structuredClone = value => JSON.parse(JSON.stringify(value));
globalThis.crypto = {getRandomValues: array => { array.set(__random(array.length)); return array; }};
globalThis.console = {log:__log,error:__log,warn:__log};
globalThis.URL = class {
  constructor(value) {
    const parsed = __url(String(value));
    if (!parsed) throw new Error('无效的地址');
    Object.assign(this,parsed);
  }
};
globalThis.atob = value => __base64(value,false);
globalThis.btoa = value => __base64(value,true);
let next = 0;
const pending = new Map();
globalThis.nousCutNative = {postMessage: body => new Promise((resolve,reject) => {
  const id = ++next;
  pending.set(id,{resolve,reject});
  __send(JSON.stringify(body),id);
})};
globalThis.__nativeReply = (id,body,error) => {
  const request = pending.get(id);
  if (!request) return;
  pending.delete(id);
  if (error) request.reject(new Error(error));
  else request.resolve(JSON.parse(body));
};
const timers = new Map();
globalThis.setTimeout = (callback,delay = 0) => {
  const id = ++next;
  timers.set(id,callback);
  __timer(id,delay);
  return id;
};
globalThis.clearTimeout = id => timers.delete(id);
globalThis.__fireTimer = id => {const callback = timers.get(id); timers.delete(id); callback?.();};
globalThis.AbortController = class {
  constructor() {
    const listeners = new Set();
    this.signal = {aborted:false,addEventListener:(_,fn) => listeners.add(fn),removeEventListener:(_,fn) => listeners.delete(fn)};
    this.abort = () => {
      if (this.signal.aborted) return;
      this.signal.aborted = true;
      for (const fn of listeners) fn();
      listeners.clear();
    };
  }
};
// Import after the runtime primitives have been installed.
import('./local.mjs').then(() => {
  globalThis.__api = (id,route,data) => nousCutLocal.api(route,JSON.parse(data)).then(
    value => __result(id,JSON.stringify(value ?? null),''),
    error => __result(id,'null',error.message)
  );
  __ready();
});
