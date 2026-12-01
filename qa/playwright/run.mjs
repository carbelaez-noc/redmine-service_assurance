// Mini-harness Playwright (librería) — el test-runner oficial se cuelga con
// node 26 (esmLoaderHost). Ejecuta lib/NN-*.mjs secuencialmente, 1 worker.
import { chromium } from 'playwright';
import fs from 'fs';

const BASE = 'https://helpdesk.soporte24.cloud';
const OUT = new URL('./output/', import.meta.url).pathname;
fs.mkdirSync(OUT, { recursive: true });

let failures = 0;
const results = [];
export function check(cond, msg) {
  if (!cond) throw new Error('ASSERT: ' + msg);
}
export { BASE, OUT };
export function expect(locator) {
  return {
    async toBeVisible(timeout = 15000) {
      await locator.waitFor({ state: 'visible', timeout });
    },
    async toBeHidden(timeout = 15000) {
      await locator.waitFor({ state: 'hidden', timeout });
    },
    async toContainText(re, timeout = 15000) {
      await expectText(locator, re, timeout);
    },
  };
}
async function expectText(locator, re, timeout) {
  const t0 = Date.now();
  for (;;) {
    const t = (await locator.textContent().catch(() => '')) || '';
    if (re.test(t)) return;
    if (Date.now() - t0 > timeout) throw new Error('ASSERT text ' + re + ' no aparece; actual: ' + t.slice(0, 120));
    await new Promise((r) => setTimeout(r, 400));
  }
}

export async function newPage(browser, viewport) {
  const ctx = await browser.newContext({
    ignoreHTTPSErrors: true, storageState: './storage.json',
    ...(viewport ? { viewport } : {}),
  });
  const page = await ctx.newPage();
  const errs = [];
  page.on('pageerror', (e) => errs.push('pageerror: ' + String(e && e.message || e)));
  page.on('console', (m) => { if (m.type() === 'error' && !/Failed to load resource/.test(m.text())) errs.push('console: ' + m.text()); });
  return { page, ctx, errs };
}

export async function gateValue(page) {
  return page.locator('#ev-ans').inputValue();
}

export async function saveBadge(page) {
  try {
    await page.waitForFunction(
      () => /Guardado \d{2}:\d{2}(:\d{2})?/.test(document.getElementById('sa-saved')?.textContent || ''),
      { timeout: 20000 }
    );
  } catch (e) {
    const t = await page.locator('#sa-saved').textContent().catch(() => '?');
    throw new Error('saveBadge timeout, badge actual: ' + (t || '').slice(0, 120));
  }
  return page.locator('#sa-saved').textContent();
}

import t01 from './lib/01-ans-no.mjs';
import t02 from './lib/02-ans-si.mjs';
import t03 from './lib/03-copiar-fechas.mjs';
import t04 from './lib/04-fechas.mjs';
import t05 from './lib/05-multicircuito.mjs';
import t06 from './lib/06-ajax.mjs';
import t07 from './lib/07-conciliacion.mjs';
import t08 from './lib/08-catalogos.mjs';
import t09 from './lib/09-xlsx.mjs';
import t10 from './lib/10-visual.mjs';
import t11 from './lib/11-reg-textos.mjs';
import t12 from './lib/12-reg-tabb.mjs';
import t13 from './lib/13-reg-errorc.mjs';
import t14 from './lib/14-reg-acciones.mjs';
import t15 from './lib/15-reg-clientes.mjs';

const mods = [['01-ans-no', t01], ['02-ans-si', t02], ['03-copiar-fechas', t03],
  ['04-fechas', t04], ['05-multicircuito', t05], ['06-ajax', t06],
  ['07-conciliacion', t07], ['08-catalogos', t08], ['09-xlsx', t09], ['10-visual', t10],
  ['11-reg-textos', t11], ['12-reg-tabb', t12], ['13-reg-errorc', t13], ['14-reg-acciones', t14], ['15-reg-clientes', t15]];

const only = process.argv[2]; // ej: 01-ans-no
for (const [m, fn] of mods) {
  if (only && !m.startsWith(only)) continue;
  const t0 = Date.now();
  let browser = null;
  try {
    browser = await chromium.launch({ channel: 'chrome', args: ['--disable-dev-shm-usage', '--no-sandbox'] });
    await fn(browser);
    results.push({ test: m, status: 'PASS', ms: Date.now() - t0 });
    console.log(`PASS ${m} (${Date.now() - t0}ms)`);
  } catch (e) {
    failures++;
    results.push({ test: m, status: 'FAIL', error: String(e && e.message || e).slice(0, 400), ms: Date.now() - t0 });
    console.log(`FAIL ${m}: ${(e && e.stack || e).split('\n').slice(0, 12).join(' | ').slice(0, 600)}`);
  } finally {
    if (browser) await browser.close().catch(() => {});
  }
}
fs.writeFileSync(OUT + 'results.json', JSON.stringify(results, null, 2));
console.log(`\nTOTAL: ${results.length} PASS=${results.filter((r) => r.status === 'PASS').length} FAIL=${failures}`);
process.exit(failures ? 1 : 0);
