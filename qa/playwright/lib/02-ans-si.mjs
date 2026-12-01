// 02 — ANS Sí: derivados, sin ID manual, intervalos actualizan B/C/D (caso 49).
import { BASE, check, newPage, saveBadge, expect } from '../run.mjs';

export default async function (browser) {
  const { page, ctx, errs } = await newPage(browser);
  try {
    await page.goto(`${BASE}/service_assurance/cases/49`, { waitUntil: 'networkidle' });
    await expect(page.locator('#ev-ans')).toBeVisible();
    await page.locator('#ev-ans').selectOption('true');
    await expect(page.locator('#tab-b')).toBeVisible();
    await expect(page.locator('#tab-c')).toBeVisible();
    // Los paneles se muestran al activar su pestaña (Marlon cambia de tab)
    await page.locator('[data-tab="panel-b"]').click();
    await expect(page.locator('#panel-b')).toBeVisible();
    await page.locator('[data-tab="panel-c"]').click();
    await expect(page.locator('#panel-c')).toBeVisible();
    await page.locator('[data-tab="panel-b"]').click();
    const prov = await page.locator('#ev-provider').textContent();
    check(prov.trim().length > 0, 'proveedor derivado visible');
    check((await page.locator('#ev-serviceid').count()) === 0, 'sin ID servicio en B');
    check((await page.locator('text=ID del servicio').count()) === 0, 'sin texto ID servicio');
    const chip0 = await page.locator('.sa-nb-chip .sa-chiphead').nth(0).textContent();
    check(/Mbps|Gbps|Kbps|Capacidad no registrada/.test(chip0), 'capacidad con unidad: ' + chip0.slice(0, 80));
    await page.locator('[data-tab="panel-c"]').click();
    await expect(page.locator('#panel-c')).toBeVisible();
    await page.evaluate(() => {
      document.querySelectorAll('#sa-nb-chips .sa-nb-trow').forEach((r) => {
        const n = r.querySelector('input[name$="[note]"]');
        if (n && n.value === 'pw02 intervalo') r.remove();
      });
    });
    await page.locator('.sa-flow button[data-t="save"]').click();
    await saveBadge(page);
    const before = await page.locator('#sa-sum-0').textContent();
    await page.locator('[data-addtime="0"]').click();
    const rows = page.locator('#sa-times-0 .sa-nb-trow');
    const row = rows.nth(await rows.count() - 1);
    await row.locator('select').selectOption('tecnica');
    const tmin = await page.locator('#sa-form').getAttribute('data-tmin');
    const t1 = new Date(new Date(tmin.replace(' ', 'T')).getTime() + 30 * 60000);
    const t2 = new Date(t1.getTime() + 30 * 60000);
    const fmt = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}T${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`;
    await row.locator('input[name$="[start_at]"]').fill(fmt(t1));
    await row.locator('input[name$="[end_at]"]').fill(fmt(t2));
    await row.locator('input[name$="[note]"]').fill('pw02 intervalo');
    await expect(row.locator('.sa-dur')).toContainText(/30 min/);
    const after = await page.locator('#sa-sum-0').textContent();
    check(after !== before, 'total circuito actualizado');
    const url0 = page.url();
    await page.locator('.sa-flow button[data-t="save"]').click();
    await saveBadge(page);
    check(page.url() === url0, 'sin recarga');
    await row.locator('[data-rmtime]').click();
    await page.locator('.sa-flow button[data-t="save"]').click();
    await saveBadge(page);
    const real = errs.filter((e) => !/Error: /.test(e));
    check(real.length === 0, 'sin errores JS: ' + real.slice(0, 2).join(' | '));
  } finally { await ctx.close(); }
}
