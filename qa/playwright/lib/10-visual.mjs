// 10 — Responsive: 3 viewports, sin desbordes, diálogos, capturas.
import { BASE, check, newPage, OUT } from '../run.mjs';

export default async function (browser) {
  for (const vp of [
    { name: 'desktop-1440', width: 1440, height: 900 },
    { name: 'desktop-1920', width: 1920, height: 1080 },
    { name: 'movil-390', width: 390, height: 844 },
  ]) {
    const { page, ctx, errs } = await newPage(browser);
    try {
      await page.setViewportSize({ width: vp.width, height: vp.height });
      await page.goto(`${BASE}/service_assurance/cases/49`, { waitUntil: 'networkidle' });
      check((await page.locator('#ev-ans').count()) === 1, vp.name + ' gate visible');
      const overflow = await page.evaluate(() => document.scrollingElement.scrollWidth - document.documentElement.clientWidth);
      check(overflow <= 1, vp.name + ' sin desbordamiento (' + overflow + 'px)');
      check(await page.locator('#tab-b').isVisible(), vp.name + ' tab B');
      check(await page.locator('#tab-c').isVisible(), vp.name + ' tab C');
      const dis = await page.evaluate(() =>
        [...document.querySelectorAll('#sa-form input:disabled, #sa-form select:disabled')]
          .filter((el) => el.offsetParent !== null).length);
      check(dis === 0, vp.name + ' sin deshabilitados visibles');
      if ((await page.locator('#btn-reject').count()) > 0) {
        await page.locator('#btn-reject').click();
        check(await page.locator('#dlg-reject').isVisible(), vp.name + ' dialogo rechazo');
        await page.screenshot({ path: OUT + `${vp.name}-dlg-reject.png` });
        await page.locator('#dlg-rej-cancel').click();
      }
      await page.screenshot({ path: OUT + `${vp.name}-caso.png`, fullPage: true });
      const real = errs.filter((e) => !/Error: /.test(e));
      check(real.length === 0, vp.name + ' sin errores JS');
    } finally { await ctx.close(); }
  }
}
