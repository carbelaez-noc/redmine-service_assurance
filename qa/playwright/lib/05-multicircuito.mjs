// 05 — Multicircuito: 3 x 5, sin doble conteo. Limpia al final.
import { BASE, check, newPage, saveBadge, expect } from '../run.mjs';

export default async function (browser) {
  const { page, ctx, errs } = await newPage(browser);
  try {
    await page.goto(`${BASE}/service_assurance/cases/49`, { waitUntil: 'networkidle' });
    await page.locator('[data-tab="panel-c"]').click();
    for (const cid of ['PW-C1', 'PW-C2', 'PW-C3']) {
      const chip = page.locator('#sa-nb-chips .sa-nb-chip', { hasText: cid });
      if ((await chip.count()) > 0) await chip.first().locator('[data-unlink]').click();
    }
    for (const cid of ['PW-C1', 'PW-C2', 'PW-C3']) {
      await page.locator('#sa-nb-manual-cid').fill(cid);
      await page.locator('#sa-nb-manual-note').fill('qa pw05');
      await page.locator('#sa-nb-manual-add').click();
    }
    const added = [];
    for (const cid of ['PW-C1', 'PW-C2', 'PW-C3']) {
      const n = await page.locator('#sa-nb-chips .sa-nb-chip', { hasText: cid }).count();
      if (n > 0) added.push(cid);
    }
    check(added.length === 3, '3 circuitos manuales');
    const fmt = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}T${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`;
    const allIx = await page.locator('[data-addtime]').evaluateAll((els) => els.map((e) => e.getAttribute('data-addtime')));
    const ixes = allIx.slice(-3);
    check(ixes.length === 3, '3 botones addtime nuevos');
    const tmin = await page.locator('#sa-form').getAttribute('data-tmin');
    const base = new Date(new Date(tmin.replace(' ', 'T')).getTime() + 60 * 60000);
    for (let c = 0; c < 3; c++) {
      const ix = ixes[c];
      const off = c === 2 ? 30 : 0;
      for (let i = 0; i < 5; i++) {
        await page.locator(`[data-addtime="${ix}"]`).click();
        const row = page.locator(`#sa-times-${ix} .sa-nb-trow`).nth(i);
        await row.locator('select').selectOption('tecnica');
        const s = new Date(base.getTime() + (i * 70 + off) * 60000);
        await row.locator('input[name$="[start_at]"]').fill(fmt(s));
        await row.locator('input[name$="[end_at]"]').fill(fmt(new Date(s.getTime() + 60 * 60000)));
      }
    }
    let durs = [];
    for (const ix of ixes) durs = durs.concat(await page.locator(`#sa-times-${ix} .sa-dur`).allTextContents());
    check(durs.filter((t) => t.includes('1 h')).length === 15, '15 duraciones 1h en nuevos');
    for (const ix of ixes)
      await expect(page.locator(`#sa-sum-${ix}`)).toContainText(/Total circuito: Indisponibilidad: 5 h/);
    await expect(page.locator('#calc-contract')).toContainText(/6 h 10 min/);
    await page.locator('.sa-flow button[data-t="save"]').click();
    await saveBadge(page);
    // Limpieza: retirar solo los 3 manuales PW- (los preexistentes se conservan)
    for (const cid of ['PW-C1', 'PW-C2', 'PW-C3']) {
      const chip = page.locator('#sa-nb-chips .sa-nb-chip', { hasText: cid });
      if ((await chip.count()) > 0) await chip.first().locator('[data-unlink]').click();
    }
    await page.locator('.sa-flow button[data-t="save"]').click();
    await saveBadge(page);
    const real = errs.filter((e) => !/Error: /.test(e));
    check(real.length === 0, 'sin errores JS');
  } finally { await ctx.close(); }
}
