// Puts the page, the WebAssembly file, the blueprint and the devnet settings in one folder.
// The key is a throwaway devnet key: 32 random bytes in a file, funded by the devnet itself.
// usage: node site.js <site folder> <WebAssembly file> <blueprint> <devnet settings> <throwaway key file>
import { cp, readFile, writeFile } from 'node:fs/promises';
import { join } from 'node:path';

const [site, wasm, blueprint, settings, key] = process.argv.slice(2);
await cp(new URL('page', import.meta.url), site, { recursive: true });
const shim = new URL('node_modules/@bjorn3/browser_wasi_shim/dist', import.meta.url);
await cp(shim, join(site, 'browser_wasi_shim'), { recursive: true });
await cp(wasm, join(site, 'browser-registry-proof.wasm'));
await cp(blueprint, join(site, 'plutus.json'));
const { networkMagic } = JSON.parse(await readFile(settings, 'utf8'));
await writeFile(
  join(site, 'devnet.json'),
  JSON.stringify({
    networkMagic,
    throwawayKeyHex: (await readFile(key)).toString('hex'),
    // the defaults of the creation command
    parameters: {
      registrationCost: 0,
      minimumTip: 0,
      processTime: 600_000,
      retractTime: 300_000,
      bookingWidth: 300_000,
    },
  }),
);
