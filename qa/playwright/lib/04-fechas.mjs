// 04 — Fechas: rechazos en navegador y backend.
import { BASE, check, newPage, expect } from '../run.mjs';

export default async function (browser) {
  const { page, ctx, errs } = await newPage(browser);
  try {
    await page.goto(`${BASE}/service_assurance/cases/49`, { waitUntil: 'networkidle' });
    await page.locator('[data-tab="panel-c"]').click();
    const ix = await page.locator('[data-addtime]').evaluateAll((els) => els.map((e) => e.getAttribute('data-addtime'))).then((a) => a[0]);
    await page.locator(`[data-addtime="${ix}"]`).click();
    const rows = page.locator(`#sa-times-${ix} .sa-nb-trow`);
    const row = rows.nth(await rows.count() - 1);
    await row.locator('select').selectOption('tecnica');
    const badge = page.locator('#sa-saved');
    const fill = async (s, e) => {
      await row.locator('input[name$="[start_at]"]').fill(s);
      await row.locator('input[name$="[end_at]"]').fill(e);
      await page.locator('.sa-flow button[data-t="save"]').click();
    };
    await fill('2026-11-20T10:00', '2026-11-20T09:00');
    await expect(badge).toContainText(/Error|posterior/);
    await row.locator('input[name$="[start_at]"]').fill('2026-11-20T10:00');
    await row.locator('input[name$="[end_at]"]').fill('');
    await page.locator('.sa-flow button[data-t="save"]').click();
    await expect(badge).toContainText(/Error/);
    await fill('2099-01-01T10:00', '2099-01-01T11:00');
    await expect(badge).toContainText(/Error|futura/i);
    await fill('2020-01-01T10:00', '2020-01-01T11:00');
    await expect(badge).toContainText(/Error|mínimo/i);
    await row.locator('[data-rmtime]').click();
    await page.locator('.sa-flow button[data-t="save"]').click();
    await expect(badge).toContainText(/Guardado/);
    const real = errs.filter((e) => !/Error: /.test(e));
    check(real.length === 0, 'sin errores JS reales');
  } finally { await ctx.close(); }
}
