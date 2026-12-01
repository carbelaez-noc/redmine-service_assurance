import { BASE, check, newPage, expect, saveBadge } from '../run.mjs';
// 12-reg-tabb: §2 — B incompleta en rojo, completa en verde, sin recarga (caso 59 QA).
export default async function (browser) {
  const { page, ctx, errs } = await newPage(browser);
  try {
    await page.goto(`${BASE}/service_assurance/cases/49`, { waitUntil: 'networkidle' });
    const tabB = () => page.locator('#tab-b').getAttribute('class');
    check(((await tabB()) || '').includes('ok'), 'B inicia verde');
    await page.locator('[data-tab="panel-b"]').click();
    await page.locator('#evaluation_external_case').fill('');
    await page.locator('.sa-flow button[data-t="save"]').click();
    await saveBadge(page);
    check(((await tabB()) || '').includes('todo'), 'B roja sin escalamiento');
    await page.locator('#evaluation_external_case').fill('E-9');
    await page.locator('.sa-flow button[data-t="save"]').click();
    await saveBadge(page);
    check(((await tabB()) || '').includes('ok'), 'B verde restaurada sin recarga');
  } finally { await ctx.close(); }
}
