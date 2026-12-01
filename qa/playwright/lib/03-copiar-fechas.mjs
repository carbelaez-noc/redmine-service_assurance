// 03 — Copiar fechas: un solo intervalo, re-copia actualiza sin duplicar.
import { BASE, check, newPage, saveBadge, expect } from '../run.mjs';

export default async function (browser) {
  const { page, ctx, errs } = await newPage(browser);
  try {
    await page.goto(`${BASE}/service_assurance/cases/59`, { waitUntil: 'networkidle' });
    // El 59 puede estar no_aplica de la prueba 01: reabrir para dejarlo pendiente
    if ((await page.locator('input[value="Reabrir"]').count()) > 0) {
      await Promise.all([
        page.waitForResponse((r) => r.url().includes('/reopen'), { timeout: 20000 }),
        page.locator('input[value="Reabrir"]').click(),
      ]);
      await page.reload({ waitUntil: 'networkidle' });
      // Confirmar reapertura efectiva antes de mutar
      await page.waitForFunction(
        () => [...document.querySelectorAll('.sa-flow')].some((el) => /Guardar avance/.test(el.textContent || '')),
        { timeout: 5000 }
      );
    }
    await page.locator('#ev-ans').selectOption('true');
    const ext0 = await page.locator('#evaluation_external_case').inputValue().catch(() => '');
    if (!ext0.trim()) {
      await page.locator('[data-tab="panel-b"]').click();
      await page.locator('#evaluation_external_case').fill('E-59');
      await page.locator('.sa-flow button[data-t="save"]').click();
      await saveBadge(page);
    }
    await page.locator('[data-tab="panel-c"]').click();
    await page.locator('[data-tab="panel-c"]').click();
    // Garantizar circuito 0 (manual QA)
    if ((await page.locator('#sa-nb-chips .sa-nb-chip').count()) === 0) {
      await page.locator('#sa-nb-manual-cid').fill('PW-COPY');
      await page.locator('#sa-nb-manual-note').fill('qa pw03');
      await page.locator('#sa-nb-manual-add').click();
    }
    await page.locator('[data-tab="panel-c"]').click();
    await expect(page.locator('#panel-c')).toBeVisible();
    const rows0 = page.locator('#sa-times-0 .sa-nb-trow');
    while ((await rows0.count()) > 0) await rows0.nth(0).locator('[data-rmtime]').click();
    check((await rows0.count()) === 0, 'circuito 0 limpio');
    await page.locator('[data-copyticket="0"]').click();
    await page.waitForTimeout(500);
    check((await rows0.count()) === 1, 'una fila tras copiar');
    check(await page.locator('[data-copyticket="0"]').isDisabled(), 'boton deshabilitado tras copiar');
    await page.locator('[data-copyticket="0"]').click({ force: true });
    await page.waitForTimeout(500);
    check((await rows0.count()) === 1, 'doble copia no duplica');
    // Modificar fechas manualmente re-habilita
    await rows0.nth(0).locator('input[name$="[start_at]"]').fill('2026-11-20T10:00');
    await page.waitForTimeout(300);
    check(await page.locator('[data-copyticket="0"]').isEnabled(), 'boton re-habilitado al editar');
    await page.locator('[data-copyticket="0"]').click();
    await page.waitForTimeout(500);
    check((await rows0.count()) === 1, 're-copia actualiza sin crear');
    await page.locator('.sa-flow button[data-t="save"]').click();
    await saveBadge(page);
    if (!ext0.trim()) {
      await page.locator('[data-tab="panel-b"]').click();
      await page.locator('#evaluation_external_case').fill('');
      await page.locator('.sa-flow button[data-t="save"]').click();
      await saveBadge(page);
    }
    await page.reload({ waitUntil: 'networkidle' });
    check((await page.locator('#sa-times-0 .sa-nb-trow').count()) === 1, 'persiste 1 intervalo');
    const real = errs.filter((e) => !/Error: /.test(e));
    check(real.length === 0, 'sin errores JS: ' + real.slice(0, 2).join(' // '));
  } finally { await ctx.close(); }
}
