// 01 — ANS No: ocultación total + catálogo + cierre + persistencia (caso 59 QA).
import { BASE, OUT, check, newPage, expect } from '../run.mjs';

export default async function (browser) {
  const { page, ctx, errs } = await newPage(browser);
  try {
    await page.goto(`${BASE}/service_assurance/cases/59`, { waitUntil: 'networkidle' });
    check(await page.locator('#ev-ans').count() === 1, 'gate visible');

    await page.locator('#ev-ans').selectOption('');
    for (const id of ['#tab-b', '#tab-c', '#panel-b', '#panel-c'])
      check(await page.locator(id).isHidden(), id + ' oculto sin decisión');

    await page.locator('#ev-ans').selectOption('false');
    // Normalizar: limpiar motivo previo (el diálogo lee del DOM; sin guardar,
    // con No el botón Guardar está oculto por diseño).
    await page.locator('#ev-noaplica-catalogo').selectOption('');
    await page.locator('#ev-noaplica-motivo').fill('');
    for (const id of ['#tab-b', '#tab-c', '#panel-b', '#panel-c'])
      check(await page.locator(id).isHidden(), id + ' oculto con No');
    check(await page.locator('.sa-flow button[data-t="to_conciliate"]').isHidden(), 'conciliar oculto');
    check(await page.locator('#ev-noaplica').isVisible(), 'bloque noaplica visible');
    check(await page.locator('#ev-noaplica-catalogo').isVisible(), 'catalogo visible');
    const opts = await page.locator('#ev-noaplica-catalogo option').allTextContents();
    check(opts.length > 2, 'catalogo con opciones');
    check(await page.locator('#btn-noaplica').isVisible(), 'btn cerrar visible');

    await page.locator('#btn-noaplica').click();
    check(await page.locator('#dlg-discard').isVisible(), 'dialogo abre');
    await page.locator('#dlg-dis-ok').click();
    check((await page.locator('#err-dis').textContent()).includes('Seleccione'), 'exige motivo');

    await page.locator('#dlg-dis-catalogo').selectOption('CLIENTE');
    await page.locator('#dlg-dis-motivo').fill('falla interna QA pw01');
    await page.locator('#dlg-dis-ok').click();
    await page.waitForURL(/service_assurance\/cases\/59/, { timeout: 20000 });
    await page.waitForLoadState('networkidle');
    await expect(page.locator('.sa-flow', { hasText: /no_aplica|finalizado/i }).nth(0)).toBeVisible();

    await page.reload({ waitUntil: 'networkidle' });
    check(await page.locator('#tab-b').isHidden(), 'B oculto tras reload');
    check((await page.locator('#ev-ans').inputValue()) === 'false', 'gate preserva No');
    check((await page.locator('#ev-noaplica-motivo').inputValue()).includes('falla interna QA pw01'), 'motivo persiste');
    const real = errs.filter((e) => !/Error: /.test(e));
    check(real.length === 0, 'sin errores JS: ' + real.slice(0, 2).join(' | '));
  } finally {
    await ctx.close();
  }
}
