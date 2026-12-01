# Suite Playwright — Service Assurance (P9.2 cierre)

10 pruebas funcionales end-to-end (gate ANS No/Sí, copiar fechas, fechas,
multicircuito, AJAX, conciliación, catálogos, XLSX, responsive).

## Requisitos

- Node 18+ y `npm i -D playwright` (o `npx playwright install chromium`).
- Cuenta existente y autorizada en Redmine DEV (no crear usuarios).
- Sesión: exportar `storage.json` con la cookie `_redmine_session`
  (formato Playwright storageState) junto a `run.mjs`.

## Ejecución

```bash
node run.mjs            # las 10 pruebas
node run.mjs 05-multi   # una prueba (prefijo)
```

Incluye `channel: 'chrome'` (el headless-shell 1148 del CDN llega
truncado); si el runner oficial se cuelga con tu Node, `run.mjs` usa la
librería directamente con mini-asserts propios.
