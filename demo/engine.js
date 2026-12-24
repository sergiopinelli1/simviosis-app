/* Simviosis · motor de disponibilidad de turnos
   Puro JS sin dependencias: se reutiliza tal cual en la app Expo/React Native. */
(function (root) {
  const RES = {
    hiper:  { name: 'Cámara hiperbárica', short: 'Hiperbárica', cap: 1, color: '#00D96C' },
    luz:    { name: 'Luz roja e infrarroja', short: 'Luz roja', cap: 2, color: '#E43A22' },
    botas:  { name: 'Botas de compresión', short: 'Botas', cap: 2, color: '#1756E6' },
    sauna:  { name: 'Sauna seco', short: 'Sauna', cap: 3, color: '#5B25DB' },
    crio:   { name: 'Crioterapia', short: 'Crio', cap: 3, color: '#1E8BFF' },
  };
  // Un paso ocupa uno o más recursos (contraste = 1 sauna + 1 crio) durante "min" minutos.
  const S = {
    hiper: m => ({ k: 'hiper', label: 'Cámara hiperbárica', res: ['hiper'], min: m }),
    luz: m => ({ k: 'luz', label: 'Luz roja', res: ['luz'], min: m }),
    botas: m => ({ k: 'botas', label: 'Botas de compresión', res: ['botas'], min: m }),
    sauna: m => ({ k: 'sauna', label: 'Sauna seco', res: ['sauna'], min: m }),
    crio: m => ({ k: 'crio', label: 'Crioterapia', res: ['crio'], min: m }),
    contraste: m => ({ k: 'contraste', label: 'Contraste', res: ['sauna', 'crio'], min: m }),
  };
  const SUELTAS = [
    { id: 't-hiper', name: 'Cámara hiperbárica', steps: [S.hiper(70)], price: 85000 },
    { id: 't-luz', name: 'Luz roja e infrarroja', steps: [S.luz(24)], price: 40000 },
    { id: 't-sauna', name: 'Sauna seco', steps: [S.sauna(30)], price: 40000 },
    { id: 't-botas', name: 'Botas de compresión', steps: [S.botas(20)], price: 40000 },
    { id: 't-crio', name: 'Crioterapia', steps: [S.crio(10)], price: 40000 },
    { id: 't-contraste', name: 'Terapia de contraste', steps: [S.contraste(25)], price: 40000 },
    // Cámara larga de 90 min (Sergio 18/12), además de la de 70.
    { id: 't-hiperlarga', name: 'Cámara hiperbárica', steps: [S.hiper(90)], price: 85000 },
  ];
  // Pass day (Sergio 18/12): todas las terapias en una visita: luz, botas, sauna y crio (o contraste al final).
  // Con cámara, la cámara va primero. Minutos de circuito (supuesto): luz 24, botas 20, sauna 20, crio 5, contraste 25.
  const PASES = [
    { id: 'pd-cam', name: 'Pass day con cámara', steps: [S.hiper(70), S.luz(24), S.botas(20), S.crio(5), S.sauna(20)] },
    { id: 'pd-cam-c', name: 'Pass day con cámara · final contraste', steps: [S.hiper(70), S.luz(24), S.botas(20), S.contraste(25)] },
    { id: 'pd', name: 'Pass day sin cámara', steps: [S.luz(24), S.botas(20), S.crio(5), S.sauna(20)] },
    { id: 'pd-c', name: 'Pass day sin cámara · final contraste', steps: [S.luz(24), S.botas(20), S.contraste(25)] },
  ];
  // Varias terapias sueltas juntas, en el orden elegido: id "combo:hiper,luz".
  function combo(id) {
    const ks = id.slice(6).split(','), ts = ks.map(k => SUELTAS.find(t => t.id === 't-' + k));
    if (ks.length < 2 || ts.some(t => !t) || new Set(ks).size !== ks.length) return null;
    return { id, name: ts.map(t => t.name).join(' + '), steps: ts.flatMap(t => t.steps) };
  }
  // Bloques de cada circuito (una visita = un bloque). Cámara de 60 → 70 por descompresión.
  const CIRCUITOS = {
    // Protocolo base (Sergio 17/12): la base de todos; los demás = base + cámara. Web: "Membresía mensual sin cámara hiperbárica".
    'deporte-base': { name: 'Protocolo base', long: 'Protocolo base', blocks: [
      { id: 'dpb-1', name: 'Día 1', steps: [S.sauna(20), S.crio(5), S.luz(24)] },
      { id: 'dpb-2', name: 'Día 2', steps: [S.sauna(20), S.crio(5), S.botas(20)] },
      { id: 'dpb-3', name: 'Día 3', steps: [S.luz(24), S.sauna(20), S.botas(20)] } ] },
    longevidad: { name: 'Longevidad', blocks: [
      { id: 'lon-1', name: 'Día 1', steps: [S.luz(24), S.hiper(70), S.sauna(20)] },
      { id: 'lon-2', name: 'Día 2', steps: [S.luz(24), S.sauna(20)] },
      { id: 'lon-3', name: 'Día 3', steps: [S.luz(24), S.hiper(70), S.crio(3)] } ] },
    // Web, página de longevidad: "Membresía mensual bienestar" (3 visitas por semana + 1 sauna libre).
    bienestar: { name: 'Bienestar', blocks: [
      { id: 'bie-1', name: 'Día 1', steps: [S.luz(24), S.hiper(70), S.sauna(20)] },
      { id: 'bie-2', name: 'Día 2', steps: [S.luz(24), S.sauna(20)] },
      { id: 'bie-3', name: 'Día 3', steps: [S.luz(24), S.sauna(20), S.crio(3)] } ] },
    deporte: { name: 'Rendimiento deportivo', blocks: [
      { id: 'dep-1', name: 'Día 1', steps: [S.hiper(70), S.crio(5), S.luz(24)] },
      { id: 'dep-2', name: 'Día 2', steps: [S.contraste(25), S.botas(30)] },
      { id: 'dep-3', name: 'Día 3', steps: [S.luz(24), S.crio(5), S.botas(20)] } ] },
    estetica: { name: 'Estética', blocks: [
      { id: 'est-1', name: 'Día 1', steps: [S.luz(24), S.crio(3)] },
      { id: 'est-2', name: 'Día 2', steps: [S.luz(24), S.sauna(20), S.botas(20)] },
      { id: 'est-3', name: 'Día 3', steps: [S.luz(24), S.crio(3), S.botas(20), S.sauna(20)] } ] },
    restored: { name: 'Restored Athletic', blocks: [
      { id: 'res-1', name: 'Sesión', steps: [S.hiper(70), S.crio(5), S.luz(24)] } ] },
    tissue: { name: 'Tissue Repair', blocks: [
      { id: 'tis-1', name: 'Sesión', steps: [S.hiper(90), S.luz(24)] } ] },
  };
  // Membresías de una sola terapia: cámara 1, 2 o 3 veces por semana; el resto 3 o 5.
  const MEMB = [['hiper', 'Cámara hiperbárica', [1, 2, 3]], ['luz', 'Luz roja', [3, 5]], ['sauna', 'Sauna seco', [3, 5]],
    ['botas', 'Compresión', [3, 5]], ['crio', 'Crioterapia', [3, 5]], ['contraste', 'Terapia de contraste', [3, 5]]];
  for (const [k, n, veces] of MEMB) {
    const suelta = SUELTAS.find(t => t.id === 't-' + k);
    for (const v of veces) CIRCUITOS[`m-${k}-${v}`] = { name: n, long: `Membresía ${n} · ${v}x por semana`, weekly: v, single: true,
      blocks: [{ id: `m-${k}-${v}-s`, name: 'Membresía', steps: suelta.steps }] };
  }
  // Sesiones libres por semana incluidas en cada protocolo (web, dic 2026). Se renuevan cada lunes.
  const EXTRAS = { longevidad: [S.sauna(20), S.botas(20)], deporte: [S.botas(30), S.botas(30), S.sauna(20)],
    estetica: [S.sauna(20), S.sauna(20), S.botas(20), S.botas(20)], 'deporte-base': [S.sauna(20)], bienestar: [S.sauna(20)] };
  for (const [k, c] of Object.entries(CIRCUITOS)) c.extras = EXTRAS[k] || [];
  for (const [k, c] of Object.entries(CIRCUITOS)) { c.weekly = c.weekly || 3; c.long = c.long || (k === 'restored' || k === 'tissue' ? c.name : 'Membresía ' + c.name); }
  const RULES = { slotStep: 10, weeklyLimit: 3, minChangeHours: 2 };

  const pad = n => String(n).padStart(2, '0');
  const ymd = d => `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
  const parse = s => { const [y, m, d] = s.split('-').map(Number); return new Date(y, m - 1, d); };
  const hhmm = m => `${pad(Math.floor(m / 60) % 24)}:${pad(m % 60)}`;
  // Horario (Sergio, 16/12): L-V 8-13 y 15-22, sáb 10-20, dom cerrado. Devuelve los tramos abiertos.
  // Aperturas extra del host (Sergio 19/12): { 'AAAA-MM-DD': [[inicio, fin], ...] } que se suman al horario base.
  let EXTRA = {};
  const setExtra = m => { EXTRA = m || {}; };
  function hours(date) {
    const wd = parse(date).getDay();
    const base = wd === 0 ? [] : wd === 6 ? [[600, 1200]] : [[480, 780], [900, 1320]];
    const all = base.concat(EXTRA[date] || []).map(r => r.slice()).sort((a, b) => a[0] - b[0]);
    const out = []; for (const r of all) { const l = out[out.length - 1]; if (l && r[0] <= l[1]) l[1] = Math.max(l[1], r[1]); else out.push(r); }
    return out.length ? out : null;
  }
  const span = date => { const h = hours(date); return h && [h[0][0], h[h.length - 1][1]]; };
  // Día cerrado entero (feriado o cierre) cargado por el host.
  const closedDay = (state, date) => state.blocks.some(k => k.date === date && k.allDay);
  // Convierte una oferta + hora de inicio en tramos con horario (sin tiempo de cambio).
  function segments(steps, start) {
    let t = start;
    return steps.map(s => { const seg = { k: s.k, label: s.label, res: s.res, start: t, end: t + s.min }; t += s.min; return seg; });
  }
  const active = b => b.status !== 'cancelado';
  // Minutos que separan otra fecha de ésta, si es la misma o la de al lado (una sesión del dueño puede pasar la medianoche).
  const corre = (date, otra) => { if (otra === date) return 0; const n = Math.round((parse(otra) - parse(date)) / 864e5); return Math.abs(n) === 1 ? n * 1440 : null; };
  // Ocupación máxima de un recurso dentro de [a,b) en una fecha.
  function maxLoad(state, date, res, a, b, ignoreId) {
    const iv = [];
    for (const bk of state.bookings) {
      if (!active(bk) || bk.id === ignoreId) continue;
      const m = corre(date, bk.date); if (m == null) continue;
      for (const sg of bk.segs) if (sg.res.includes(res) && sg.start + m < b && sg.end + m > a) iv.push([Math.max(a, sg.start + m), Math.min(b, sg.end + m)]);
    }
    let max = 0;
    for (const [p] of iv.concat([[a]])) { let c = 0; for (const [x, y] of iv) if (x <= p && y > p) c++; if (c > max) max = c; }
    return max;
  }
  function blocked(state, date, res, a, b) {
    return state.blocks.some(k => { if (k.allDay || (k.res !== 'all' && k.res !== res)) return false;
      const m = corre(date, k.date); return m != null && m >= 0 && k.start + m < b && k.end + m > a; });
  }
  // ¿Entra esta secuencia empezando a "start"? Devuelve null si sí, o el motivo si no.
  // state.free (solo el dueño, Sergio 24/12): vale cualquier hora del día; cupos y bloqueos siguen contando.
  function check(state, date, steps, start, ignoreId) {
    const h = state.free ? [[0, Infinity]] : hours(date);
    if (!h || closedDay(state, date)) return 'cerrado';
    const segs = segments(steps, start), end = segs[segs.length - 1].end;
    if (!h.some(([a, b]) => start >= a && end <= b)) return 'fuera de horario';
    for (const sg of segs) for (const r of sg.res) {
      if (blocked(state, date, r, sg.start, sg.end)) return `${RES[r].short} bloqueado`;
      if (maxLoad(state, date, r, sg.start, sg.end, ignoreId) + 1 > RES[r].cap) return `${RES[r].short} completo`;
    }
    return null;
  }
  function slots(state, date, steps, opts = {}) {
    const h = state.free ? [[0, 1440]] : hours(date); if (!h || closedDay(state, date)) return [];
    const out = [];
    for (const [a, z] of h) for (let t = a; t < z; t += RULES.slotStep) {
      if (opts.notBefore != null && t < opts.notBefore) continue;
      if (!check(state, date, steps, t, opts.ignoreId)) out.push(t);
    }
    return out;
  }
  // Semana lunes-domingo; las sesiones del plan no se acumulan.
  function weekKey(date) { const d = parse(date); const wd = (d.getDay() + 6) % 7; d.setDate(d.getDate() - wd); return ymd(d); }
  function weekUsed(state, clientId, date) {
    const wk = weekKey(date);
    return state.bookings.filter(b => b.client === clientId && b.plan && active(b) && weekKey(b.date) === wk).length;
  }
  function canChange(b, now) {
    const [y, m, d] = b.date.split('-').map(Number);
    const at = new Date(y, m - 1, d, 0, b.start);
    return (at - now) / 36e5 >= RULES.minChangeHours;
  }
  // Sesiones por semana de un protocolo (3 en los circuitos; 1 a 5 en las membresías por terapia).
  const weekly = plan => (CIRCUITOS[plan] && CIRCUITOS[plan].weekly) || RULES.weeklyLimit;
  function book(state, { client, date, offer, start, plan, limit }) {
    if (plan) {
      const max = limit || RULES.weeklyLimit;
      if (weekUsed(state, client, date) >= max) throw new Error(`Ya usaste las ${max} sesiones de esa semana`);
    }
    const why = check(state, date, offer.steps, start);
    if (why) throw new Error('Ese horario ya no está disponible (' + why + ')');
    const b = { id: 'b' + Math.random().toString(36).slice(2, 9), client, date, start, offerId: offer.id, name: offer.name,
      plan: !!plan, status: 'reservado', steps: offer.steps, segs: segments(offer.steps, start), end: start + offer.steps.reduce((a, s) => a + s.min, 0) };
    state.bookings.push(b);
    return b;
  }
  function move(state, id, date, start, offer) {
    const b = state.bookings.find(x => x.id === id);
    const why = check(state, date, offer.steps, start, id);
    if (why) throw new Error('No entra en ese horario (' + why + ')');
    Object.assign(b, { date, start, steps: offer.steps, segs: segments(offer.steps, start), end: start + offer.steps.reduce((a, s) => a + s.min, 0) });
    return b;
  }
  function findOffer(id) {
    for (const t of SUELTAS) if (t.id === id) return t;
    for (const t of PASES) if (t.id === id) return t;
    if (String(id).startsWith('combo:')) return combo(id);
    for (const c of Object.values(CIRCUITOS)) for (const b of c.blocks) if (b.id === id) return { ...b, name: c.name + ' · ' + b.name };
    return null;
  }
  const STEP = S;
  const api = { setExtra, STEP, weekly, span, closedDay, RES, SUELTAS, PASES, combo, CIRCUITOS, RULES, hours, segments, check, slots, book, move, weekUsed, weekKey, canChange, findOffer, ymd, parse, hhmm, maxLoad };
  if (typeof module !== 'undefined') module.exports = api; else root.SimEngine = api;
})(this);
