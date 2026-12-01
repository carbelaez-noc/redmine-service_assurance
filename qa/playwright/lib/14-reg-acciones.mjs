import { BASE, check, newPage, expect } from '../run.mjs';
// 14-reg-acciones: §3+§4 — botón visible con contraste; acciones según ANS (59 Sí, 58 No).
export default async function (browser) {
  const { page, ctx, errs } = await newPage(browser);
  try {
    await page.goto(`${BASE}/service_assurance/cases/59`, { waitUntil: 'networkidle' });
    const btn = page.locator('.sa-flow button[data-t="to_conciliate"]');
    await expect(btn).toBeVisible();
    check((((await btn.textContent()) || '').trim().length > 3), 'botón con texto visible');
    const st = await btn.evaluate((el) => { const s = getComputedStyle(el); return s.color + '|' + s.backgroundColor; });
    check(st.split('|')[0] !== st.split('|')[1], 'contraste fg!=bg ' + st);
    check(!(await page.locator('#ev-noaplica').isVisible()), 'No aplica oculto con ANS Sí');
    check(!(await page.locator('#btn-noaplica').isVisible()), 'btn-noaplica oculto con ANS Sí');
    await page.goto(`${BASE}/service_assurance/cases/58`, { waitUntil: 'networkidle' });
    check((await page.locator('#ev-ans').inputValue()) === 'false', 'caso 58 gate No');
    check((await page.locator('.sa-flow button[data-t="save"]').count()) === 0, 'sin Guardar en No');
    check((await page.locator('.sa-flow button[data-t="to_conciliate"]').count()) === 0, 'sin conciliar en No');
  } finally { await ctx.close(); }
}
