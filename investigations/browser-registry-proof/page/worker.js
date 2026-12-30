// Runs the Haskell program in a worker. A line with a request makes the worker send that request, waiting
// for it, and append the raw answer to the program's input. No request or answer is interpreted here.
import { ConsoleStdout, File, OpenFile, WASI } from './browser_wasi_shim/index.js';

const hex = (buffer) =>
  Array.from(new Uint8Array(buffer), (b) => b.toString(16).padStart(2, '0')).join('');
const bytes = (text) => Uint8Array.from(text.match(/../g) ?? [], (pair) => parseInt(pair, 16));

const send = ({ method, path, query, body }) => {
  const search = new URLSearchParams(query).toString();
  const request = new XMLHttpRequest();
  request.open(method, `/api/v1${path}${search && `?${search}`}`, false);
  request.responseType = 'arraybuffer';
  request.setRequestHeader('accept', 'application/json');
  if (body?.json !== undefined) {
    request.setRequestHeader('content-type', 'application/json');
    request.send(JSON.stringify(body.json));
  } else if (body?.cborHex !== undefined) {
    request.setRequestHeader('content-type', 'application/cbor');
    request.send(bytes(body.cborHex));
  } else {
    request.send();
  }
  const headers = request.getAllResponseHeaders().trim().split('\r\n');
  return {
    status: request.status,
    headers: headers.map((line) => line.split(/: (.*)/s).slice(0, 2)),
    bodyHex: hex(request.response),
  };
};

let compiled;

const load = async (url) => {
  const started = performance.now();
  const file = await (await fetch(url)).arrayBuffer();
  const fetched = performance.now();
  compiled = await WebAssembly.compile(file);
  return {
    bytes: file.byteLength,
    fetchMs: fetched - started,
    compileMs: performance.now() - fetched,
  };
};

const run = async (document) => {
  const started = performance.now();
  const encoder = new TextEncoder();
  const input = new File(encoder.encode(`${JSON.stringify(document)}\n`));
  const exchanges = [];
  const errors = [];
  let result;
  let waitedMs = 0;
  const output = ConsoleStdout.lineBuffered((line) => {
    const written = JSON.parse(line);
    if (!written.request) {
      result = written;
      return;
    }
    const asked = performance.now();
    const response = send(written.request);
    waitedMs += performance.now() - asked;
    exchanges.push({ request: written.request, response });
    const reply = encoder.encode(`${JSON.stringify(response)}\n`);
    const extended = new Uint8Array(input.data.length + reply.length);
    extended.set(input.data);
    extended.set(reply, input.data.length);
    input.data = extended;
  });
  const wasi = new WASI(
    [],
    [],
    [new OpenFile(input), output, ConsoleStdout.lineBuffered((line) => errors.push(line))],
    { debug: false },
  );
  const code = wasi.start(
    await WebAssembly.instantiate(compiled, { wasi_snapshot_preview1: wasi.wasiImport }),
  );
  if (code !== 0) throw new Error(`the program ended with ${code}: ${errors.join('\n')}`);
  return { result, exchanges, totalMs: performance.now() - started, waitedMs };
};

self.onmessage = async ({ data: { id, url, document } }) => {
  try {
    self.postMessage({ id, value: await (url ? load(url) : run(document)) });
  } catch (error) {
    self.postMessage({ id, failure: error.message });
  }
};
