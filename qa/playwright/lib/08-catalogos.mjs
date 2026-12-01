// 08 — Catálogos vía UI funcional (sin página de admin: requiere reconfirmar
// contraseña y no disponemos de ella; el mecanismo settings+fallback ya está
// cubierto por harness backend). Casos 58 (no aplica) y 105 (por conciliar).
import { BASE, check, newPage } from '../run.mjs';

export default async function (browser) {
  const { page, ctx, errs } = await newPage(browser);
  try {
    await page.goto(`${BASE}/service_assurance/cases/58`, { waitUntil: 'networkidle' });
    const noa = await page.locator('#ev-noaplica-catalogo option').allTextContents();
    check(noa.length > 2, 'noaplica con opciones: ' + noa.length);
    check(noa.join('|').includes('Otro motivo'), 'noaplica incluye Otro motivo');
    await page.goto(`${BASE}/service_assurance/cases/105`, { waitUntil: 'networkidle' });
    const rejBtn = page.locator('#btn-reject');
    if ((await rejBtn.count()) > 0) {
      await rejBtn.click();
      const rej = await page.locator('#dlg-rej-catalogo option').allTextContents();
      check(rej.length > 2, 'rechazo con opciones: ' + rej.length);
      check(rej.join('|').includes('Otro motivo'), 'rechazo incluye Otro motivo');
      await page.locator('#dlg-rej-catalogo').selectOption('OTRO');
      await page.locator('#dlg-rej-ok').click();
      await page.waitForTimeout(500);
      const errVis = await page.locator('#dlg-reject').isVisible();
      check(errVis, 'OTRO sin obs no cierra');
      await page.locator('#dlg-rej-cancel').click();
    } else {
      check(false, 'btn-reject visible en 105');
    }
    const real = errs.filter((e) => !/Error: /.test(e));
    check(real.length === 0, 'sin errores JS');
  } finally { await ctx.close(); }
}
