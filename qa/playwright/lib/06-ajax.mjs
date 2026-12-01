// 06 — AJAX: sin recarga, pestaña activa, error no borra datos.
import { BASE, check, newPage, saveBadge, expect } from '../run.mjs';

export default async function (browser) {
  const { page, ctx, errs } = await newPage(browser);
  try {
    await page.goto(`${BASE}/service_assurance/cases/49`, { waitUntil: 'networkidle' });
    if ((await page.locator('#ev-ack').count()) === 0) {
      await page.locator('.sa-flow button[data-t="to_conciliate"]').click();
      await saveBadge(page);
      await page.reload({ waitUntil: 'networkidle' });
    }
    await page.locator('[data-tab="panel-c"]').click();
    await expect(page.locator('#panel-c')).toBeVisible();
    const url0 = page.url();
    await page.locator('.sa-flow button[data-t="save"]').click();
    await saveBadge(page);
    check(page.url() === url0, 'sin recarga');
    check(await page.locator('#panel-c').isVisible(), 'pestaña C activa');
    await page.locator('[data-tab="panel-b"]').click();
    const note = 'nota persistente pw06 ' + Date.now();
    await page.locator('[name="evaluation[observations]"]').fill(note);
    await page.locator('[data-tab="panel-d"]').click();
    await page.locator('#ev-ack').fill('999999');
    await page.locator('.sa-flow button[data-t="save"]').click();
    await saveBadge(page);
    check((await page.locator('[name="evaluation[observations]"]').inputValue()) === note, 'datos no desaparecen');
    const txt = await page.locator('#sa-saved').textContent();
    check(/Guardado|Error/.test(txt), 'badge honesto: ' + txt.slice(0, 40));
    await page.locator('[data-tab="panel-d"]').click();
    await page.locator('#ev-ack').fill('');
    await page.locator('.sa-flow button[data-t="save"]').click();
    await saveBadge(page);
    const real = errs.filter((e) => !/Error: /.test(e));
    check(real.length === 0, 'sin errores JS');
  } finally { await ctx.close(); }
}
