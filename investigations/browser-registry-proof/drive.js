// Drives the page in Chromium: prepare, sign and submit until the registry exists.
// Saves what the page recorded, so the two builds can be compared on the same inputs.
// usage: node drive.js <page URL> <record file> <screenshot file>
import { writeFile } from 'node:fs/promises';
import { createRequire } from 'node:module';

const { chromium } = createRequire(import.meta.url)(process.env.PLAYWRIGHT_MODULE);
const [url, recordFile, screenshot] = process.argv.slice(2);
const browser = await chromium.launch();
const page = await browser.newPage();
const outside = [];
const problems = [];
page.on('request', (request) => {
  if (!request.url().startsWith(url)) outside.push(request.url());
});
page.on('pageerror', (error) => problems.push(error.message));
const status = page.locator('#status');
const settled = async (pattern) => {
  await page.waitForFunction(
    (source) => new RegExp(source).test(document.getElementById('status').textContent),
    `${pattern}|^Stopped`,
    { timeout: 300_000 },
  );
  const text = await status.textContent();
  console.log(text);
  if (text.startsWith('Stopped')) throw new Error(text);
  return text;
};
let failure;
try {
  await page.goto(url);
  await settled('^Ready');
  for (let step = 0; step < 4; step++) {
    await page.click('#prepare');
    await settled('^Prepared');
    await page.click('#submit');
    if ((await settled('^Confirmed|^The registry')).startsWith('The registry')) break;
  }
} catch (error) {
  failure = error;
}
const record = await page.evaluate(() => window.record);
await writeFile(
  recordFile,
  JSON.stringify({ browser: browser.version(), outside, problems, ...record }, null, 1),
);
await page.screenshot({ path: screenshot, fullPage: true });
await browser.close();
if (failure) throw failure;
if (!record.registry) throw new Error('no registry was created');
if (outside.length) throw new Error(`requests left the page's own server: ${outside}`);
