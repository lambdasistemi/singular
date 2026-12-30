import { load, run } from './program.js';

const $ = (id) => document.getElementById(id);
const say = (text) => {
  $('status').textContent = text;
};
const hex = (buffer) =>
  Array.from(new Uint8Array(buffer), (b) => b.toString(16).padStart(2, '0')).join('');
const file = async (url) => {
  const response = await fetch(url);
  if (!response.ok) throw new Error(`${url}: ${response.status}`);
  return hex(await response.arrayBuffer());
};

// What the page did, for the checks that follow: measurements and recorded inputs.
const record = { load: null, runs: [], steps: [] };
window.record = record;

// Run one document over the chain and keep what was asked and answered.
const ask = async (fields) => {
  const { result, exchanges, totalMs, waitedMs } = await run({
    ...fields,
    context: { ...settings.context, exchanges: [] },
  });
  record.runs.push({ operation: fields.operation, requests: exchanges.length, totalMs, waitedMs });
  return { result, input: { ...fields, context: { ...settings.context, exchanges } } };
};

let settings;
let prepared;
let networkMagic;

const showAddress = async () => {
  const {
    result: { address, refused },
  } = await run({
    operation: 'address',
    networkMagic,
    signingKeyHex: $('key').value,
  });
  $('address').textContent = address ?? refused;
  return address;
};

const guarded = (button, action) => async () => {
  button.disabled = true;
  try {
    await action();
  } catch (error) {
    say(`Stopped: ${error.message}`);
  }
};

$('prepare').onclick = guarded($('prepare'), async () => {
  say('Reading the chain and preparing…');
  const payer = await showAddress();
  const started = performance.now();
  const { input, result } = await ask({
    operation: 'prepare',
    payer,
    blueprintHex: settings.blueprintHex,
    parameters: settings.parameters,
  });
  if (result.refused) throw new Error(result.refused);
  prepared = result;
  record.steps.push({ step: result.step, prepareMs: performance.now() - started, input, result });
  $('prepared').textContent = JSON.stringify(result, null, 2);
  say(`Prepared: ${result.step}.`);
  $('submit').disabled = false;
});

$('submit').onclick = guarded($('submit'), async () => {
  const transactionHex = prepared.transactionHex;
  say('Signing and submitting…');
  const { result } = await ask({
    operation: 'submit',
    networkMagic,
    signingKeyHex: $('key').value,
    transactionHex,
  });
  if (result.refused) throw new Error(result.refused);
  say('Accepted. Waiting for a block…');
  for (let tries = 0; ; tries++) {
    const { result: seen } = await ask({ operation: 'inclusion', transactionHex });
    if (seen.refused) throw new Error(seen.refused);
    if (seen.included) break;
    if (tries > 120) throw new Error('not confirmed after two minutes');
    await new Promise((wake) => setTimeout(wake, 1000));
  }
  const item = document.createElement('li');
  item.textContent = `${prepared.step}: ${prepared.transactionId}`;
  $('done').append(item);
  record.steps.at(-1).confirmed = true;
  if (prepared.registry) {
    const { result: state } = await ask({ operation: 'registry', registry: prepared.registry });
    if (state.refused) throw new Error(state.refused);
    record.registry = { token: prepared.registry, ...state };
    say(`The registry ${prepared.registry} is on the chain, with root ${state.root}.`);
  } else {
    say(`Confirmed: ${prepared.step}.`);
    $('prepare').disabled = false;
  }
});

try {
  const devnet = await (await fetch('/devnet.json')).json();
  networkMagic = devnet.networkMagic;
  $('key').value = devnet.throwawayKeyHex;
  record.load = await load('/browser-registry-proof.wasm');
  settings = {
    blueprintHex: await file('/plutus.json'),
    parameters: devnet.parameters,
    context: {
      networkMagic,
      timeManifestHex: await file('/time/time-manifest.json'),
      genesisHex: await file('/time/shelley-genesis.json'),
      eraHistoryHex: await file('/time/era-history.cbor'),
    },
  };
  $('key').oninput = showAddress;
  await showAddress();
  $('prepare').disabled = false;
  say('Ready.');
} catch (error) {
  say(`Stopped: ${error.message}`);
}
