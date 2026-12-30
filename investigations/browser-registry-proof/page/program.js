// The worker, as two calls: load the WebAssembly file, run one document.
const worker = new Worker(new URL('./worker.js', import.meta.url), { type: 'module' });
const waiting = new Map();
let last = 0;

worker.onmessage = ({ data: { id, value, failure } }) => {
  const { resolve, reject } = waiting.get(id);
  waiting.delete(id);
  if (failure === undefined) resolve(value);
  else reject(new Error(failure));
};

const call = (message) =>
  new Promise((resolve, reject) => {
    last += 1;
    waiting.set(last, { resolve, reject });
    worker.postMessage({ id: last, ...message });
  });

export const load = (url) => call({ url: new URL(url, location).href });
export const run = (document) => call({ document });
