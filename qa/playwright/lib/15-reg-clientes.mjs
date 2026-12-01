import { BASE, check, newPage, expect, saveBadge } from '../run.mjs';
// 15-reg-clientes: §5 — sincronización resumen/campo (caso 59 QA).
export default async function (browser) {
  const { page, ctx, errs } = await newPage(browser);
  try {
    await page.goto(`${BASE}/service_assurance/cases/49`, { waitUntil: 'networkidle' });
    await page.locator('[data-tab="panel-b"]').click();
    await page.locator('#evaluation_affected_customers').fill('1234');
    await page.waitForTimeout(400);
    check((await page.locator('#calc-clientes').textContent()) === '1234', 'resumen en vivo 1234');
    await page.locator('.sa-flow button[data-t="save"]').click();
    await saveBadge(page);
    await page.reload({ waitUntil: 'networkidle' });
    check((await page.locator('#evaluation_affected_customers').inputValue()) === '1234', 'campo persiste 1234');
    check((await page.locator('#calc-clientes').textContent()) === '1234', 'resumen coincide 1234');
    check(/0|0/.test((await page.locator('#panel-a').textContent()) || ''), 'ticket intacto');
    await page.locator('[data-tab="panel-b"]').click();
    await page.locator('#evaluation_affected_customers').fill('0');
    await page.locator('.sa-flow button[data-t="save"]').click();
    await saveBadge(page);
  } finally { await ctx.close(); }
}
