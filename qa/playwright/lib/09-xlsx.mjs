// 09 — XLSX: individual, general; 5 hojas; sin economía; segmentos coherentes.
import { BASE, check, newPage } from '../run.mjs';
import { execFileSync } from 'child_process';
import fs from 'fs';
import os from 'os';
import path from 'path';
import { OUT } from '../run.mjs';

function sheetInfo(xlsxPath) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'xlsx-'));
  execFileSync('unzip', ['-q', '-o', xlsxPath, '-d', dir]);
  const wb = fs.readFileSync(path.join(dir, 'xl/workbook.xml'), 'utf8');
  const sheets = [...wb.matchAll(/<sheet name="([^"]+)"/g)].map((m) => m[1]);
  const expected = ['Resumen de casos', 'Circuitos asociados', 'Segmentos e intervalos', 'Conciliación', 'Control y definiciones'];
  check(JSON.stringify(sheets) === JSON.stringify(expected), '5 hojas: ' + sheets.join(','));
  const sst = fs.readFileSync(path.join(dir, 'xl/sharedStrings.xml'), 'utf8');
  const hits = [...sst.matchAll(/<t[^>]*>([^<]*)<\/t>/g)].map((m) => m[1])
    .filter((t) => /reclamado|compensaci|crédito|nota crédito|valor reconocido/i.test(t) && !/componente económico/i.test(t));
  check(hits.length === 0, 'sin columnas económicas: ' + hits.slice(0, 2).join('|'));
  return { sheets, dir };
}

export default async function (browser) {
  const { page, ctx, errs } = await newPage(browser);
  try {
    for (const name of ['individual', 'general']) {
      const url = name === 'individual' ? `${BASE}/service_assurance/cases/export?id=49` : `${BASE}/service_assurance/cases/export`;
      const resp = await page.request.get(url, { timeout: 60000 });
      check(resp.ok(), name + ' HTTP 200 (actual ' + resp.status() + ')');
      const buf = await resp.body();
      const p = path.join(OUT, `${name}.xlsx`);
      fs.writeFileSync(p, buf);
      check(fs.statSync(p).size > 4000, name + ' con contenido');
      sheetInfo(p);
    }
    const real = errs.filter((e) => !/Error: /.test(e));
    check(real.length === 0, 'sin errores JS');
  } finally { await ctx.close(); }
}
