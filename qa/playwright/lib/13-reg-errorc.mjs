import { BASE, check, newPage, expect, saveBadge } from '../run.mjs';
// 13-reg-errorc: §2+§6 — error en C no marca B; error rojo contextual; al corregir limpia (caso 59 QA).
export default async function (browser) {
  const { page, ctx, errs } = await newPage(browser);
  try {
    await page.goto(`${BASE}/service_assurance/cases/49`, { waitUntil: 'networkidle' });
    await page.locator('[data-tab="panel-c"]').click();
    const endInput = page.locator('#sa-nb-chips input[name$="[end_at]"]').first();
    const origEnd = await endInput.inputValue();
    await endInput.fill('2030-01-01T00:00');
    await page.waitForTimeout(2500); // deja que el autosave dispare y se asiente
    await page.waitForFunction(() => /Error:/.test(document.getElementById('sa-saved')?.textContent || ''), { timeout: 20000 });
    check(((await page.locator('#sa-saved').getAttribute('class')) || '').includes('sa-err'), 'badge con clase error');
    const badgeColor = await page.locator('#sa-saved').evaluate((el) => getComputedStyle(el).color);
    check(/179|183|185|196|211/.test(badgeColor), 'badge rojo ' + badgeColor);
    const badgeTxt = (await page.locator('#sa-saved').textContent()) || '';
    check(/(2084624\.CO|COCOFIB10110828I)\s*·\s*intervalo 1:/.test(badgeTxt), 'mensaje contextual con circuito: ' + badgeTxt);
    check(!/Circuito 0 fila/.test(badgeTxt), 'sin indices internos');
    check(((await page.locator('#tab-b').getAttribute('class')) || '').includes('ok'), 'B sigue verde con error en C');
    check(await page.locator('#sa-err-goto').isVisible(), 'enlace revisar en C visible');
    await page.locator('#sa-err-goto').click();
    await page.waitForTimeout(500);
    await page.locator('#sa-nb-chips input[name$="[end_at]"]').first().fill(origEnd);
    await page.waitForTimeout(2500);
    check(/Guardado/.test(await saveBadge(page)), 'guardado tras corregir');
    check(((await page.locator('#sa-nb-chips .sa-rowerr').first().textContent().catch(() => '')) || '').trim() === '', 'sin error pegado');
    check(!((await page.locator('#sa-saved').getAttribute('class')) || '').includes('sa-err'), 'badge sin clase error');
    check(!(await page.locator('#sa-err-goto').isVisible()), 'enlace oculto tras corregir');
  } finally { await ctx.close(); }
}
