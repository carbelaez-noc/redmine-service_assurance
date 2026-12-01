import { BASE, check, newPage, expect } from '../run.mjs';
// 11-reg-textos: §1 — textos eliminados y etiquetas simplificadas (caso 32, solo lectura).
export default async function (browser) {
  const { page, ctx, errs } = await newPage(browser);
  try {
    await page.goto(`${BASE}/service_assurance/cases/32`, { waitUntil: 'networkidle' });
    const body = await page.locator('body').textContent();
    check(!body.includes('Sin esta decisión no se habilita'), 'sin hint ANS');
    check(!body.includes('Las fechas no aceptan futuro'), 'sin hint ventana');
    check(!body.includes('Proveedor (derivado'), 'sin etiqueta vieja proveedor');
    check(!body.includes('Tipo de afectación (derivado'), 'sin etiqueta vieja impacto');
    await page.locator('[data-tab="panel-b"]').click();
    await expect(page.locator('#panel-b label').filter({ hasText: /^Proveedor$/ })).toBeVisible();
    check((await page.locator('#panel-b label').filter({ hasText: /^Tipo de afectación$/ }).count()) === 1, 'etiqueta impacto exacta');
    const tabs = await page.locator('.sa-tabbar [data-tab]').evaluateAll((els) => els.map((e) => e.getAttribute('data-tab') + ':' + e.className));
    check(tabs.some((t) => t.startsWith('panel-b:') && t.includes('ok')), 'tab B verde caso 32: ' + JSON.stringify(tabs));
  } finally { await ctx.close(); }
}
