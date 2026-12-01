// 07 — Conciliación simplificada.
import { BASE, check, newPage, saveBadge, expect } from '../run.mjs';

export default async function (browser) {
  const { page, ctx, errs } = await newPage(browser);
  try {
    await page.goto(`${BASE}/service_assurance/cases/38`, { waitUntil: 'networkidle' });
    const ext0 = await page.locator('#evaluation_external_case').inputValue().catch(() => '');
    const cli0 = await page.locator('#evaluation_affected_customers').inputValue().catch(() => '');
    if ((await page.locator('#ev-reported-at').count()) === 0) {
      await page.locator('[data-tab="panel-b"]').click();
      if (!ext0.trim()) await page.locator('#evaluation_external_case').fill('E-59');
      if (!cli0.trim()) await page.locator('#evaluation_affected_customers').fill('1233');
      await page.locator('.sa-flow button[data-t="save"]').click();
      await saveBadge(page);
      await page.locator('.sa-flow button[data-t="to_conciliate"]').click();
      await saveBadge(page);
      await page.reload({ waitUntil: 'networkidle' });
      await page.waitForSelector('[data-tab="panel-d"]', { timeout: 15000 });
    }
    for (const sel of ['#ev-claim-due', '#ev-ack-hint', 'text=Fecha límite de reclamación',
      'text=Fuente del límite', 'text=Estado de reclamación', 'text=según envío y límite',
      'text=No puede superar el tiempo objetado']) check((await page.locator(sel).count()) === 0, 'ausente: ' + sel);
    await page.locator('[data-tab="panel-d"]').click();
    for (const sel of ['#ev-reported-at', '#ev-sent-on', '#ev-downtime-d', '#ev-ack', '#ev-diff'])
      await expect(page.locator(sel)).toBeVisible();
    const down = parseInt(await page.locator('#ev-downtime-d').inputValue(), 10);
    check(down > 0, 'objetado>0, actual=' + down);
    await page.locator('#ev-ack').fill(String(Math.floor(down / 2)));
    await page.locator('.sa-flow button[data-t="save"]').click();
    await saveBadge(page);
    const diff = parseInt(await page.locator('#ev-diff').inputValue(), 10);
    check(diff === down - Math.floor(down / 2), 'diferencia auto');
    await page.locator('#ev-ack').fill(String(down + 100));
    const ext1 = await page.locator('#evaluation_external_case').inputValue().catch(() => '');
    if (!ext1.trim()) {
      await page.locator('[data-tab="panel-b"]').click();
      await page.locator('#evaluation_external_case').fill('E-38');
      await page.locator('.sa-flow button[data-t="save"]').click();
      await saveBadge(page);
      await page.locator('[data-tab="panel-d"]').click();
    }
    if ((await page.locator('#btn-accept').count()) > 0) {
      await page.locator('#btn-accept').click();
      await page.locator('#dlg-acc-date').fill('2026-11-27');
      await page.locator('#dlg-acc-min').fill(String(down + 100));
      await page.locator('#dlg-acc-motivo').fill('pw07 invalido');
      await page.locator('#dlg-acc-ok').click();
      await expect(page.locator('#err-acc')).toContainText(/no puede superar/i);
      await page.locator('#dlg-acc-cancel').click();
    }
    await page.locator('#ev-ack').fill('');
    await page.locator('[data-tab="panel-b"]').click();
    if (!cli0.trim()) await page.locator('#evaluation_affected_customers').fill('');
    await page.locator('.sa-flow button[data-t="save"]').click();
    await saveBadge(page);
    const real = errs.filter((e) => !/Error: /.test(e));
    check(real.length === 0, 'sin errores JS: ' + real.slice(0, 2).join(' // '));
  } finally { await ctx.close(); }
}
