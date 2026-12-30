// Pruebas de app/idiomas.js. Uso: node app/idiomas.test.js
const assert = require('assert'), fs = require('fs'), path = require('path');
const I = require('./idiomas.js'), t = s => I.traducir('en', s);
const casos = {
  'Longevidad · Día 1': 'Longevity · Day 1', 'lun 5 ene': 'Mon 5 Jan', 'mar 3 mar · 10:30': 'Tue 3 Mar · 10:30', 'Confirmar  mar 3 mar 10:30': 'Confirm Tue 3 Mar 10:30',
  'Membresía Cámara hiperbárica · 2x por semana': 'Hyperbaric chamber membership · 2x a week', 'Luz roja 24′ → Sauna seco 20′': 'Red light 24′ → Dry sauna 20′',
  'Contraste 24′ (3 ciclos de sauna 5′ + crio 3′)': 'Contrast 24′ (3 cycles of sauna 5′ + cryo 3′)', 'entrené y comí sano': 'worked out and ate healthy', 'Diciembre 2026': 'December 2026', '7,5 h': '7.5 h', 'Cámara hiperbárica · 70 min': 'Hyperbaric chamber · 70 min', 'Fecha de nacimiento *': 'Date of birth *', '3 días con terapias en diciembre': '3 days with therapies in December', 'Contraste 15 min · Luz roja 24 min': 'Contrast 15 min · Red light 24 min', 'sáb 26 dic: Bien': 'Sat 26 Dec: Good',
  'Lunes 28/12 a las 10:00 hs · Longevidad · Día 1. Si no podés venir, cancelala desde la app.': 'Monday 28 Dec at 10:00 · Longevity · Day 1. If you can\'t come, cancel it in the app.',
  'Listo: lun 5 ene a las 10:00': 'Done: Mon 5 Jan at 10:00', 'Texto que nadie tradujo': 'Texto que nadie tradujo', 'Total $85.000': 'Total ARS 85,000',
};
for (const [de, a] of Object.entries(casos)) assert.strictEqual(t(de), a);
assert.strictEqual(I.traducir('es', 'lun 5 ene'), 'lun 5 ene');

// Precios: pesos + recargo, al dólar oficial de compra (sueltas +20%, pass day +30%).
I.ponerDolar(1605);
assert.strictEqual(t('Total $160.500 · Seña 20% $32.100'), 'Total USD 120 · 20% deposit USD 24');
assert.strictEqual(I.enDolares(160500, 'passday'), 130);
assert.strictEqual(I.enDolares(160500, 'suelta'), 120);

// Todo error que la base le puede mostrar a un cliente tiene traducción. Estos son solo del panel de host:
const HOST = /host|cliente de antes|Versión inválida|Solo |dueño|equipo$|Ciclos|inválido|inválidos|Demasiadas|Cada día|El motivo|El protocolo tiene|del bloque|de un bloque|ese bloque|marcar que|marcá|Esa semana ya|no se cobra|no es de la sesión|ocupó|Falta la|No se pudo|dalo de baja|Sin cliente|desconocida|Veces por|Ya reservó|de tu protocolo$|^%$/i;
const sql = path.join(__dirname, '..', 'supabase'), sin = new Set();
for (const f of ['schema.sql', ...fs.readdirSync(path.join(sql, 'migrations')).map(x => 'migrations/' + x)])
  for (const m of fs.readFileSync(path.join(sql, f), 'utf8').matchAll(/raise exception '((?:[^']|'')*)'/gi)) { const s = m[1].replace(/''/g, "'").replace(/%/g, '3'); if (!HOST.test(m[1]) && t(s) === s) sin.add(m[1]); }
assert.deepStrictEqual([...sin], [], 'errores de la base sin traducir');
console.log('idiomas: ok');
