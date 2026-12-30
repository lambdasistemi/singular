// Gives every recorded preparation to both builds and compares the answers.
// Then changes one input at a time and requires the answer to differ, so the comparison is known to be able to fail.
// usage: node compare.js <record file> <native program> <WebAssembly file>
import { execFile } from 'node:child_process';
import { readFile } from 'node:fs/promises';
import { isDeepStrictEqual } from 'node:util';
import { WASI, File, OpenFile, ConsoleStdout } from '@bjorn3/browser_wasi_shim';

const [recordFile, native, wasmFile] = process.argv.slice(2);
const record = JSON.parse(await readFile(recordFile, 'utf8'));
const compiled = await WebAssembly.compile(await readFile(wasmFile));

const runNative = (input) =>
  new Promise((resolve, reject) => {
    const child = execFile(native, { maxBuffer: 1 << 28 }, (error, out) =>
      error ? reject(error) : resolve(JSON.parse(out)),
    );
    child.stdin.end(JSON.stringify(input));
  });
const runWasm = async (input) => {
  const chunks = [];
  const wasi = new WASI(
    [],
    [],
    [
      new OpenFile(new File(new TextEncoder().encode(JSON.stringify(input)))),
      new ConsoleStdout((chunk) => chunks.push(chunk.slice())),
      ConsoleStdout.lineBuffered(console.error),
    ],
    { debug: false },
  );
  wasi.start(await WebAssembly.instantiate(compiled, { wasi_snapshot_preview1: wasi.wasiImport }));
  return JSON.parse(await new Blob(chunks).text());
};

let failed = 0;
const check = (name, good, detail = '') => {
  if (!good) failed += 1;
  console.log(`${good ? 'ok  ' : 'FAIL'}  ${name}${detail && `: ${detail}`}`);
};
const units = (answer) => JSON.stringify(answer.executionUnits);

if (record.steps.length === 0) throw new Error('the record holds no preparation');
for (const { step, input, result } of record.steps) {
  const [fromNative, fromWasm] = await Promise.all([runNative(input), runWasm(input)]);
  check(
    `${step}: the page's answer is repeated by the WebAssembly build`,
    isDeepStrictEqual(fromWasm, result),
  );
  check(
    `${step}: same transaction bytes`,
    Boolean(fromNative.transactionHex) && fromNative.transactionHex === fromWasm.transactionHex,
    `${(fromNative.transactionHex?.length ?? 0) / 2} bytes, ${fromNative.transactionId}`,
  );
  check(`${step}: same execution units`, units(fromNative) === units(fromWasm), units(fromNative));
  check(`${step}: same answer in every other field`, isDeepStrictEqual(fromNative, fromWasm));
}

// One input changed: the application's configuration is part of the created registry.
const { step, input } = record.steps.at(-1);
const changed = structuredClone(input);
changed.parameters.processTime += 1;
const [original, nativeChanged, wasmChanged] = await Promise.all([
  runNative(input),
  runNative(changed),
  runWasm(changed),
]);
check(
  `${step}, processing time one millisecond longer: still a transaction`,
  Boolean(wasmChanged.transactionHex),
);
check(
  `${step}, processing time one millisecond longer: the comparison sees it`,
  original.transactionHex !== wasmChanged.transactionHex,
);
check(
  `${step}, processing time one millisecond longer: both builds change alike`,
  nativeChanged.transactionHex === wasmChanged.transactionHex,
);
process.exit(failed ? 1 : 0);
