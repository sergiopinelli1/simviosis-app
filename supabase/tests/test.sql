-- Pruebas de reglas de turnos. Correr con: supabase/tests/run.sh
\set QUIET on
create function como(em text) returns void language plpgsql as $$
declare uid uuid;
begin
  select id into uid from auth.users where email = em;
  if uid is null then insert into auth.users (email) values (em) returning id into uid; end if;
  perform set_config('request.jwt.claim.sub', uid::text, false);
  perform set_config('request.jwt.claim.email', em, false);
end $$;
create function falla(q text, esperado text) returns void language plpgsql as $$
begin
  execute q;
  raise exception 'FALLÓ: se esperaba error "%" en: %', esperado, q;
exception when others then
  if sqlerrm like 'FALLÓ%' or position(esperado in sqlerrm) = 0 then raise exception 'FALLÓ: % → %', q, sqlerrm; end if;
end $$;
create function igual(a anyelement, b anyelement, que text) returns void language plpgsql as $$
begin if a is distinct from b then raise exception 'FALLÓ %: obtuve %, esperaba %', que, a, b; end if; end $$;
grant execute on function como(text), falla(text, text), igual(anyelement, anyelement, text) to authenticated;
create table dia as select semana(current_date) + 7 as lun; -- lunes que viene
grant select on dia to authenticated;

-- 1) Dueño
select como('sergio@test.com'); set role authenticated;
select igual(soy_el_dueno(), true, 'primer dueño');
reset role; select como('otro@test.com'); set role authenticated;
select igual(soy_el_dueno(), false, 'segundo no es dueño');
select igual(es_host(), false, 'otro no es host');

-- 2) El host da de alta a Ana con protocolo; Ana entra después y ve su ficha
reset role; select como('sergio@test.com'); set role authenticated;
insert into clientes (email, nombre, estado, protocolo, proximo_pago) values ('ana@test.com', 'Ana', 'activo', 'longevidad', current_date + 20);
insert into clientes (email, nombre, estado) values ('c1@test.com', 'C1', 'activo'), ('c2@test.com', 'C2', 'activo'), ('c3@test.com', 'C3', 'activo');
reset role; select como('ana@test.com'); set role authenticated;
select igual((select protocolo from clientes), 'longevidad', 'ana vinculada');

-- 3) Bob se registra solo: nuevo → pide sueltas → pendiente; no puede reservar ni activarse solo
reset role; select como('bob@test.com'); set role authenticated;
select igual((select estado from clientes), 'nuevo', 'bob nuevo');
select falla($$ select guardar_mis_datos('', '1995-01-01', '11', array['bienestar']) $$, 'Completá');
select falla($$ select guardar_mis_datos('Bob Pérez', '1995-01-01', '11 5555', array[]::text[]) $$, 'Completá');
select falla($$ select guardar_mis_datos('Bob Pérez', '1995-01-01', '11 5555', array['bienestar'], true) $$, 'Completá');
select falla($$ select guardar_mis_datos('Bob Pérez', '1995-01-01', '11 5555', array['bienestar'], true, 'otro') $$, 'Completá');
select falla($$ select guardar_mis_datos('Bob Pérez', '1995-01-01', '11 5555', array['bienestar'], true, 'google', null, 'x') $$, 'Sexo inválido');
select guardar_mis_datos('Bob Pérez', '1995-01-01', '11 5555', array['bienestar', 'dolores', 'cirugia', 'competicion'], true, 'otro', 'Un amigo del club', 'hombre', true);
select falla($$ select guardar_mis_datos('Bob Otro', '1990-01-01', '11 6666', array['bienestar'], true, 'google', null, 'hombre') $$, 'ya están cargados'); -- después solo los cambia un host
select igual((select sexo from clientes where email = 'bob@test.com'), 'hombre'::text, 'sexo guardado');
select igual((select acepta_promos from clientes where email = 'bob@test.com'), true, 'promos guardado');
select elegir_alta('sueltas');
select igual((select estado from clientes), 'pendiente', 'bob pendiente');
update clientes set estado = 'activo';
select igual((select estado from clientes), 'pendiente', 'bob no se activa solo');
select falla($$ select reservar('t-hiper', (select lun from dia), 600) $$, 'habilitada');
select falla($$ insert into bloqueos (fecha) values (current_date) $$, 'row-level security');
reset role; select como('sergio@test.com'); set role authenticated;
update clientes set estado = 'activo', protocolo = null where email = 'bob@test.com';

-- 4) Cupos: la cámara es de a uno; cada equipo se libera al terminar su tramo
reset role; select como('bob@test.com'); set role authenticated;
select reservar('t-hiper', (select lun from dia), 600);
select falla($$ select reservar('t-luz', (select lun from dia), 620) $$, 'otra sesión'); -- no se superpone con la suya
select falla($$ select reservar('lon-1', (select lun from dia), 576) $$, 'no es de tu protocolo'); -- bob no tiene ese protocolo
select poner_motivo((select id from turnos where oferta_id = 't-hiper' limit 1), 'Post cirugía');
select igual((select motivo from turnos where oferta_id = 't-hiper' limit 1), 'Post cirugía', 'motivo guardado');
reset role; select como('ana@test.com'); set role authenticated;
select falla($$ select poner_motivo((select id from turnos where oferta_id = 't-hiper' limit 1), 'x') $$, 'inexistente'); -- no es suya
select falla($$ select reservar('lon-1', (select lun from dia), 576) $$, 'Hiperbárica completo');
select reservar('lon-1', (select lun from dia), 480); -- luz 480, cámara 504-574, sauna 574
select falla($$ select reservar('t-hiper', (select lun from dia), 750) $$, 'fuera de horario'); -- cruza el mediodía
select falla($$ select reservar('t-luz', (select lun from dia) + 6, 600) $$, 'cerrado'); -- domingo
-- Varias sueltas juntas y pass day (18/12).
select falla($$ select reservar('combo:luz,luz', (select lun from dia) + 1, 900) $$, 'inválida');
select falla($$ select reservar('combo:luz,nada', (select lun from dia) + 1, 900) $$, 'inválida');
do $$ declare t turnos; begin
  t := reservar('combo:hiper,luz', (select lun from dia) + 1, 900);
  if t.nombre <> 'Cámara hiperbárica + Luz roja e infrarroja' or t.fin <> 900 + 94 or jsonb_array_length(t.pasos) <> 2 then raise exception 'combo mal: % %', t.nombre, t.fin; end if;
  t := reservar('pd', (select lun from dia) + 2, 900);
  if t.nombre <> 'Pass day sin cámara' or t.fin <> 900 + 69 then raise exception 'pass day mal: % %', t.nombre, t.fin; end if;
end $$;
select falla($$ select reservar('t-luz', current_date - 1, 600) $$, 'pasó');

-- 5) Límite semanal de 3 y terapias destildadas
select reservar('lon-2', (select lun from dia) + 1, 600);
select falla($$ select reservar('lon-3', (select lun from dia) + 1, 900) $$, 'ese día'); -- una sesión del protocolo por día
select falla($$ select reservar('lon-1', (select lun from dia) + 3, 900) $$, 'ya está reservado'); -- cada día del protocolo una vez por semana
select falla($$ select mover_turno((select id from turnos where oferta_id = 'lon-2'), (select lun from dia), 900) $$, 'ese día');
select reservar('lon-3', (select lun from dia) + 2, 1000, null, '{2}'); -- sin la crio
select igual((select count(*)::int from libres where usado_en is null), 1, 'queda 1 libre');
select falla($$ select reservar('lon-2', (select lun from dia) + 3, 600) $$, '3 sesiones');
select falla($$ select reservar(null, (select lun from dia) + 7, 600, null, '{}', (select id from libres)) $$, 'misma semana');
select reservar(null, (select lun from dia) + 3, 600, null, '{}', (select id from libres));
select igual((select count(*)::int from libres where usado_en is null), 0, 'libre usada');
select igual((select count(*)::int from turnos where del_plan), 3, 'la libre no descuenta');

-- 6) Contraste: 3 personas llenan la crio
reset role; select como('sergio@test.com'); set role authenticated;
select reservar('t-contraste', (select lun from dia), 900, (select id from clientes where email = 'c1@test.com'));
select reservar('t-contraste', (select lun from dia), 900, (select id from clientes where email = 'c2@test.com'));
select reservar('t-contraste', (select lun from dia), 905, (select id from clientes where email = 'c3@test.com'));
reset role; select como('bob@test.com'); set role authenticated;
select falla($$ select reservar('t-crio', (select lun from dia), 910) $$, 'Crio completo');
select falla($$ select reservar('t-sauna', (select lun from dia), 910) $$, 'Sauna completo');
select reservar('t-crio', (select lun from dia), 930);

-- 7) Privacidad: Bob ve solo lo suyo; la ocupación no muestra quién
select igual((select count(*)::int from turnos), 2, 'bob ve sus 2 turnos');
select igual((select count(*)::int from clientes), 1, 'bob ve solo su ficha');
select igual((select count(*)::int from ocupacion((select lun from dia), (select lun from dia))), 6, 'ocupación del día');
select falla($$ select chequear(current_date, '[]') $$, 'permission denied');
reset role; select set_config('t.ana', (select id::text from turnos where oferta_id = 'lon-1'), false); select como('bob@test.com'); set role authenticated;
select falla($$ select cancelar_turno(current_setting('t.ana')::uuid) $$, 'inexistente');
select falla($$ insert into hosts (email) values ('bob@test.com') $$, 'row-level security');
select falla($$ select marcar_turno((select id from turnos limit 1), 'asistio') $$, 'Solo para hosts');

-- 8) Bloqueos del host
reset role; select como('sergio@test.com'); set role authenticated;
insert into bloqueos (fecha, recurso, inicio, fin, motivo) values ((select lun from dia) + 4, 'luz', 1000, 1100, 'mantenimiento');
insert into bloqueos (fecha, dia_entero, motivo) values ((select lun from dia) + 5, true, 'feriado');
reset role; select como('bob@test.com'); set role authenticated;
select falla($$ select reservar('t-luz', (select lun from dia) + 4, 1010) $$, 'Luz roja bloqueado');
select reservar('t-sauna', (select lun from dia) + 4, 1010);
select falla($$ select reservar('t-luz', (select lun from dia) + 5, 640) $$, 'cerrado');

-- 9) Cancelar libera el lugar; mover respeta cupos
select cancelar_turno((select id from turnos where oferta_id = 't-hiper'));
reset role; select como('ana@test.com'); set role authenticated;
reset role; select como('bob@test.com'); set role authenticated;
select reservar('t-hiper', (select lun from dia), 600);
reset role; select como('ana@test.com'); set role authenticated;
select falla($$ select mover_turno((select id from turnos where oferta_id = 'lon-1'), (select lun from dia), 560) $$, 'Hiperbárica completo');
select mover_turno((select id from turnos where oferta_id = 'lon-1'), (select lun from dia), 490);
select igual((select inicio from turnos where oferta_id = 'lon-1'), 490, 'movido');

-- 10) Membresía vencida bloquea; registrar pago habilita
reset role; select como('sergio@test.com'); set role authenticated;
update clientes set proximo_pago = ahora_ar()::date - 1 where email = 'ana@test.com'; -- fecha argentina: entre las 21 y las 24 h AR la fecha UTC ya es mañana
reset role; select como('ana@test.com'); set role authenticated;
select falla($$ select reservar('t-luz', (select lun from dia) + 8, 600) $$, 'vencida');
reset role; select como('sergio@test.com'); set role authenticated;
select registrar_pago((select id from clientes where email = 'ana@test.com'), current_date + 30);
reset role; select como('ana@test.com'); set role authenticated;
select reservar('t-luz', (select lun from dia) + 8, 600);
-- Encuesta (Sergio 19/12): el cliente responde la suya; otro no puede; el host la ve
insert into encuestas (turno_id, cliente_id, beneficios) select id, cliente_id, '{energia,sueno}' from turnos where cliente_id = mi_cliente_id() and fecha = (select lun from dia) + 8 and inicio = 600;
select falla($$ insert into encuestas (turno_id, cliente_id, beneficios) select id, cliente_id, '{volar}' from turnos where cliente_id = mi_cliente_id() limit 1 $$, 'check');
reset role; select como('bob@test.com'); set role authenticated;
select igual((select count(*)::int from encuestas), 0, 'bob no ve encuestas ajenas');
reset role; select como('sergio@test.com'); set role authenticated;
select igual((select count(*)::int from encuestas), 1, 'host ve encuestas');
reset role; select como('ana@test.com'); set role authenticated;

-- Sin cargo (Sergio 19/12): reserva como cualquiera, pero la membresía vence igual
reset role; select como('sergio@test.com'); set role authenticated;
update clientes set protocolo = 'm-hiper-1', proximo_pago = ahora_ar()::date + 30, sin_cargo = 'empleado' where email = 'c3@test.com';
select reservar('m-hiper-1-s', (select lun from dia) + 22, 1100, (select id from clientes where email = 'c3@test.com'));
update clientes set proximo_pago = ahora_ar()::date - 3 where email = 'c3@test.com';
select falla($$ select reservar('m-hiper-1-s', (select lun from dia) + 23, 1100, (select id from clientes where email = 'c3@test.com')) $$, 'vencida');
reset role; delete from turnos where cliente_id = (select id from clientes where email = 'c3@test.com');
update clientes set protocolo = null, proximo_pago = null where email = 'c3@test.com';

-- 12) Membresías por terapia: el límite semanal sale del protocolo; el host agenda por el cliente
reset role; select como('sergio@test.com'); set role authenticated;
update clientes set protocolo = 'm-hiper-1', proximo_pago = current_date + 30 where email = 'c1@test.com';
update clientes set protocolo = 'm-crio-5', proximo_pago = current_date + 30 where email = 'c2@test.com';
select reservar('m-hiper-1-s', (select lun from dia) + 14, 600, (select id from clientes where email = 'c1@test.com'));
select falla($$ select reservar('m-hiper-1-s', (select lun from dia) + 15, 600, (select id from clientes where email = 'c1@test.com')) $$, '1 sesiones');
-- Acumular (Sergio 19/12): el host le permite 3 en el mes; puede usarlas en la misma semana, siempre 1 por día
update clientes set acumula = 3 where email = 'c1@test.com';
select reservar('m-hiper-1-s', (select lun from dia) + 15, 600, (select id from clientes where email = 'c1@test.com'));
select falla($$ select reservar('m-hiper-1-s', (select lun from dia) + 15, 900, (select id from clientes where email = 'c1@test.com')) $$, 'protocolo ese día');
select reservar('m-hiper-1-s', (select lun from dia) + 16, 600, (select id from clientes where email = 'c1@test.com'));
select falla($$ select reservar('m-hiper-1-s', (select lun from dia) + 17, 600, (select id from clientes where email = 'c1@test.com')) $$, '3 sesiones de ese mes');
select falla($$ select mover_turno((select id from turnos where cliente_id = (select id from clientes where email = 'c1@test.com') and fecha = (select lun from dia) + 16), (select lun from dia) + 15, 900) $$, 'protocolo ese día');
select mover_turno((select id from turnos where cliente_id = (select id from clientes where email = 'c1@test.com') and fecha = (select lun from dia) + 16), (select lun from dia) + 17, 600);
select igual(periodo_inicio('2027-01-31'::date, '2027-01-10'::date), '2027-01-01'::date, 'período antes del vencimiento');
select igual(periodo_inicio('2027-01-31'::date, '2027-02-05'::date), '2027-01-31'::date, 'período después del vencimiento');
reset role;
delete from turnos where cliente_id = (select id from clientes where email = 'c1@test.com') and fecha in ((select lun from dia) + 15, (select lun from dia) + 17);
update clientes set acumula = null where email = 'c1@test.com';
select como('sergio@test.com'); set role authenticated;
select reservar('m-crio-5-s', (select lun from dia) + 14 + i, 600, (select id from clientes where email = 'c2@test.com')) from generate_series(0, 4) i;
select falla($$ select reservar('m-crio-5-s', (select lun from dia) + 19, 610, (select id from clientes where email = 'c2@test.com')) $$, '5 sesiones');
select falla($$ select reservar('dpb-1', (select lun from dia) + 14, 900, (select id from clientes where email = 'c2@test.com')) $$, 'no es de tu protocolo');
update clientes set protocolo = 'deporte-base' where email = 'c3@test.com';
select reservar('dpb-' || (i + 1), (select lun from dia) + 14 + i, 900, (select id from clientes where email = 'c3@test.com')) from generate_series(0, 2) i;

-- 13) Protocolo personal: el host arma los días y minutos; se valida y se reserva con mio-N
reset role; select como('sergio@test.com'); set role authenticated;
update clientes set bloques = '[{"name":"Día A","steps":[{"k":"sauna","min":30},{"k":"contraste","min":20,"res":["hiper"]}]}]', por_semana = 1 where email = 'c3@test.com';
select igual((select bloques->0->'steps'->1->'res' from clientes where email = 'c3@test.com'), '["sauna","crio"]'::jsonb, 'res rearmado desde k');
select falla($$ update clientes set bloques = '[{"steps":[{"k":"jacuzzi","min":10}]}]' where email = 'c3@test.com' $$, 'desconocida');
select falla($$ update clientes set bloques = '[{"steps":[{"k":"sauna","min":900}]}]' where email = 'c3@test.com' $$, 'Minutos');
select igual((select fin - inicio from reservar('mio-0', (select lun from dia) + 21, 900, (select id from clientes where email = 'c3@test.com'))), 50, 'dura 30+20');
select falla($$ select reservar('mio-0', (select lun from dia) + 22, 900, (select id from clientes where email = 'c3@test.com')) $$, '1 sesiones');
select falla($$ select reservar('mio-3', (select lun from dia) + 28, 900, (select id from clientes where email = 'c3@test.com')) $$, 'no existe');

-- 14) Sesiones libres semanales del protocolo y lista de espera
reset role; select como('ana@test.com'); set role authenticated;
select reservar('extra-0', (select lun from dia) + 9, 900); -- sauna libre de longevidad
select falla($$ select reservar('extra-0', (select lun from dia) + 10, 900) $$, 'Ya usaste esa sesión libre');
select reservar('extra-1', (select lun from dia) + 10, 900); -- compresión libre
select falla($$ select reservar('extra-2', (select lun from dia) + 10, 1000) $$, 'no existe');
insert into espera (cliente_id, fecha, oferta_id, nombre, pasos) values (mi_cliente_id(), (select lun from dia) + 9, 't-hiper', 'Cámara', '[]');
select igual((select count(*)::int from espera), 1, 've su espera');
reset role; select como('c1@test.com'); set role authenticated;
select igual((select count(*)::int from espera), 0, 'no ve la espera ajena');

-- 11) Registro de terapias y borrar cuenta
reset role; select como('bob@test.com'); set role authenticated;
insert into registros (cliente_id, terapia, fecha, hora, segundos, temperatura) values (mi_cliente_id(), 'sauna', current_date, 600, 900, '{"t": 85}');
select falla($$ insert into registros (cliente_id, terapia, fecha, hora, segundos) values ((select id from clientes where false), 'sauna', current_date, 600, 60) $$, 'row-level security');
select borrar_mi_cuenta();
reset role;
select igual((select count(*)::int from clientes where email = 'bob@test.com'), 0, 'bob borrado');
select igual((select count(*)::int from auth.users where email = 'bob@test.com'), 0, 'usuario borrado');
-- cliente sin mail (cargado por el host, sin app)
insert into clientes (nombre, estado) values ('Sin Mail Uno', 'activo'), ('Sin Mail Dos', 'activo');
select igual((select count(*)::int from clientes where email is null), 2, 'clientes sin mail');
-- cliente dado de baja: la ficha queda y no puede reservar
update clientes set estado = 'baja', baja_at = now() where email = 'c1@test.com';
select igual((select count(*)::int from clientes where estado = 'baja'), 1, 'baja guardada');
-- protocolos estándar editables por el host
select como('sergio@test.com'); set role authenticated;
select guardar_protocolo('longevidad', '[{"name":"Día A","steps":[{"k":"luz","min":30},{"k":"sauna","min":25}]},{"name":"Día B","steps":[{"k":"hiper","min":90}]}]'::jsonb, 2, '[{"k":"botas","min":20}]'::jsonb);
reset role;
select igual((select count(*)::int from ofertas where protocolo_id = 'longevidad'), 2, 'longevidad con 2 días');
select igual((select por_semana from protocolos where id = 'longevidad'), 2, 'longevidad 2x');
select igual((select (pasos->0->>'min')::int from ofertas where id = 'lon-1'), 30, 'minutos nuevos');
select igual((select pasos->0->>'label' from ofertas where id = 'lon-1'), 'Luz roja'::text, 'label normalizado');
select como('ana@test.com'); set role authenticated;
select falla($$ select guardar_protocolo('longevidad', '[{"name":"x","steps":[{"k":"luz","min":5}]}]'::jsonb, 3) $$, 'Solo para hosts');
reset role;
select igual((select (pasos->0->>'min')::int from ofertas where id = 't-hiperlarga'), 90, 'cámara 90 suelta');
-- precios y pagos: solo el host
select como('sergio@test.com'); set role authenticated;
select igual((select monto from precios where id = 'longevidad'), 540000, 'host ve precios');
update precios set monto = 41000 where id = 't-luz';
insert into pagos (cliente_id, protocolo, monto) select id, 'longevidad', 500000 from clientes where email = 'ana@test.com';
select igual((select count(*)::int from pagos), 1, 'host registra pago');
reset role; select como('ana@test.com'); set role authenticated;
select igual((select count(*)::int from precios where id !~ '^(toallon-|t-|pd($|-))'), 0, 'cliente no ve precios de protocolos ni membresías');
select igual((select monto from precios where id = 't-luz'), 41000, 'cliente ve el precio de la suelta');
select igual((select count(*)::int from precios where id like 'pd%'), 4, 'cliente ve el pass day');
select igual((select count(*)::int from precios where id like 'toallon-%'), 2, 'cliente ve el toallón');
select igual((select count(*)::int from pagos), 0, 'cliente no ve pagos');
select falla($$ insert into pagos (monto) values (1) $$, 'row-level security');
reset role;
select igual((select monto from precios where id = 't-luz'), 41000, 'precio editado');
-- textos editables: todos leen, solo el host edita
select como('ana@test.com'); set role authenticated;
select igual((select count(*)::int from textos where id = 'antes_de_venir'), 1, 'cliente lee antes de venir');
update textos set contenido = 'x' where id = 'antes_de_venir';
reset role;
select igual((select left(contenido, 9) from textos where id = 'antes_de_venir'), 'Guatemala'::text, 'cliente no edita textos');
select como('sergio@test.com'); set role authenticated;
update textos set contenido = '# Nuevo' where id = 'antes_de_venir';
reset role;
select igual((select contenido from textos where id = 'antes_de_venir'), '# Nuevo'::text, 'host edita textos');
-- contraste con ciclos: el total se calcula y el detalle se guarda
select igual((normalizar_paso('{"k":"contraste","min":5,"ciclo":{"sauna":8,"crio":2,"n":3}}'::jsonb)->>'min')::int, 30, 'contraste 3 x (8+2)');
select igual((normalizar_paso('{"k":"contraste","min":5,"ciclo":{"sauna":8,"crio":2,"n":3}}'::jsonb)->'ciclo'->>'n')::int, 3, 'ciclos guardados');
select falla($$ select normalizar_paso('{"k":"contraste","min":5,"ciclo":{"sauna":80,"crio":2,"n":3}}'::jsonb) $$, 'Ciclos');
select igual(normalizar_paso('{"k":"contraste","min":25}'::jsonb) ? 'ciclo', false, 'contraste sin ciclos');
-- eliminar del todo a un dado de baja (solo host, solo si está de baja)
select como('sergio@test.com'); set role authenticated;
select falla($$ select borrar_cliente((select id from clientes where email = 'ana@test.com')) $$, 'Primero dalo de baja');
select borrar_cliente((select id from clientes where email = 'c1@test.com'));
reset role;
select igual((select count(*)::int from clientes where email = 'c1@test.com'), 0, 'baja eliminada');
\echo TODAS LAS PRUEBAS PASARON

-- ---------- Aperturas (Sergio 19/12): abrir domingo y el corte de 13 a 15 ----------
select como('bob@test.com'); -- como cliente: el dueño no tiene límite de horario (24/12)
do $$
declare dom date := (ahora_ar()::date + 7) - (extract(isodow from ahora_ar()::date + 7)::int - 7);
        lun date := dom + 1;
begin
  if cardinality(franjas(dom)) <> 0 then raise exception 'domingo debería estar cerrado'; end if;
  insert into aperturas (fecha, inicio, fin) values (dom, 600, 840), (lun, 780, 900);
  if franjas(dom) <> array[int4range(600, 840)] then raise exception 'domingo abierto mal: %', franjas(dom); end if;
  if franjas(lun) <> array[int4range(480, 1320)] then raise exception 'lunes no unió los tramos: %', franjas(lun); end if;
  if chequear(dom, armar_tramos('[{"k":"sauna","res":["sauna"],"min":30}]', 660)) is not null then raise exception 'domingo abierto no deja reservar'; end if;
  if chequear(dom, armar_tramos('[{"k":"sauna","res":["sauna"],"min":30}]', 840)) is null then raise exception 'fuera de la apertura debería fallar'; end if;
  if chequear(lun, armar_tramos('[{"k":"sauna","res":["sauna"],"min":60}]', 750)) is not null then raise exception 'cruzar el mediodía abierto debería poder'; end if;
  delete from aperturas where fecha in (dom, lun);
  if chequear(lun, armar_tramos('[{"k":"sauna","res":["sauna"],"min":60}]', 750)) is null then raise exception 'sin apertura no debería cruzar el mediodía'; end if;
end $$;

-- ---------- Diario (Sergio 20/12): privado del cliente; el host solo ve totales ----------
reset role; select como('ana@test.com'); set role authenticated;
insert into diario (cliente_id, fecha, animo, actividades, nota) values (mi_cliente_id(), ahora_ar()::date, 4, '{dormi,entrene}', 'buen día');
select falla($$ insert into diario (cliente_id, fecha, animo) values (mi_cliente_id(), ahora_ar()::date + 1, 3) $$, 'row-level security');
select falla($$ insert into diario (cliente_id, fecha, animo) values (mi_cliente_id(), ahora_ar()::date - 1, 7) $$, 'check');
insert into diario (cliente_id, fecha, animo, actividades, transcripcion) values (mi_cliente_id(), ahora_ar()::date - 2, 2, '{comi_mal,alcohol,dormi_mal,sedentario,fume,cafe,poca_agua}', 'hola');
select falla($$ insert into diario (cliente_id, fecha, animo, actividades) values (mi_cliente_id(), ahora_ar()::date - 3, 2, '{inventada}') $$, 'check');
select falla($$ insert into diario (cliente_id, fecha, animo, transcripcion) values (mi_cliente_id(), ahora_ar()::date - 3, 2, repeat('a', 10001)) $$, 'check');
delete from diario where fecha = ahora_ar()::date - 2;
select falla($$ select resumen_diario(ahora_ar()::date - 30) $$, 'Solo hosts');
reset role; select como('bob@test.com'); set role authenticated;
select igual((select count(*)::int from diario), 0, 'bob no ve el diario de ana');
reset role; select como('sergio@test.com'); set role authenticated;
select igual((select count(*)::int from diario), 0, 'el host no lee notas');
select igual((resumen_diario(ahora_ar()::date - 30)->>'registros')::int, 1, 'host ve el total');
reset role;
\echo DIARIO OK

-- Recordatorio diario: cada uno prende/apaga el suyo
select como('ana@test.com'); set role authenticated;
select recordar_diario(true);
reset role;
select igual((select count(*)::int from clientes where recordar_diario), 1, 'solo ana tiene el recordatorio');
select como('ana@test.com'); set role authenticated;
select recordar_diario(false);
reset role;
select igual((select count(*)::int from clientes where recordar_diario), 0, 'ana lo apagó');
\echo RECORDAR DIARIO OK

-- Objetivos concretos, entrenamiento y sueño/energía (Sergio 20/12)
update clientes set objetivos = array['dormir', 'rendir'], entrena = '3-4' where email = 'ana@test.com';
select falla($$ update clientes set entrena = 'mucho' where email = 'ana@test.com' $$, 'check');
select falla($$ update clientes set objetivos = array['volar'] where email = 'ana@test.com' $$, 'check');
select como('ana@test.com'); set role authenticated;
insert into diario (cliente_id, fecha, animo, sueno, energia) values (mi_cliente_id(), ahora_ar()::date - 2, 4, 7.5, 4);
select falla($$ insert into diario (cliente_id, fecha, animo, energia) values (mi_cliente_id(), ahora_ar()::date - 3, 4, 9) $$, 'check');
reset role; select como('sergio@test.com'); set role authenticated;
select igual((resumen_diario(ahora_ar()::date - 30)->>'n_sueno')::int, 1, 'host ve el promedio de sueño');
reset role;
\echo OBJETIVOS ENTRENA SUENO OK

-- Cargar una sesión ya hecha (Sergio 20/12): cliente (últimas 2 semanas) y host; queda "asistió"
reset role; update clientes set estado = 'activo', protocolo = null, proximo_pago = null, sin_cargo = null where email = 'bob@test.com';
select como('bob@test.com'); set role authenticated;
select falla($$ select cargar_hecha('t-luz', (select lun from dia), 600) $$, 'ya pasaron');
select falla($$ select cargar_hecha('t-luz', (select lun from dia) - 28, 600) $$, '2 semanas');
select falla($$ select reservar('t-luz', (select lun from dia) - 13, 600) $$, 'ya pasó');
select igual((select estado from cargar_hecha('t-luz', (select lun from dia) - 13, 600)), 'asistio', 'bob carga una suelta ya hecha');
select igual((select inicio from cargar_hecha('t-crio', (select lun from dia) - 12, null)) > 600, true, 'sin hora: busca el último horario libre');
reset role; select como('sergio@test.com'); set role authenticated;
select igual((select estado from cargar_hecha('t-sauna', (select lun from dia) - 27, 600, (select id from clientes where email = 'bob@test.com'))), 'asistio', 'el host carga una de hace 4 semanas');
reset role;
\echo CARGAR HECHA OK

-- Nombre propio del protocolo personal (Sergio 20/12)
reset role; update clientes set estado = 'activo', protocolo = 'longevidad', proximo_pago = ahora_ar()::date + 30, protocolo_nombre = 'Longevidad Plus' where email = 'bob@test.com';
select como('bob@test.com'); set role authenticated;
select igual((select nombre like 'Longevidad Plus · %' from reservar('lon-2', (select lun from dia) + 14, 600)), true, 'la sesión usa el nombre propio');
reset role;
\echo PROTOCOLO NOMBRE OK

-- Avisos al cliente cuando el host mueve o cancela (Sergio 21/12)
reset role; delete from turnos where cliente_id = (select id from clientes where email = 'bob@test.com'); delete from avisos;
update clientes set protocolo = null, proximo_pago = null where email = 'bob@test.com';
select como('bob@test.com'); set role authenticated;
select reservar('t-luz', (select lun from dia) + 14, 600); select reservar('t-luz', (select lun from dia) + 15, 600);
select mover_turno((select id from turnos where fecha = (select lun from dia) + 14), (select lun from dia) + 14, 660);
select igual((select count(*)::int from avisos), 0, 'lo que cambia el propio cliente no le genera aviso');
reset role; select como('sergio@test.com'); set role authenticated;
select mover_turno((select id from turnos where fecha = (select lun from dia) + 14 and inicio = 660), (select lun from dia) + 16, 720);
select marcar_turno((select id from turnos where fecha = (select lun from dia) + 16 and inicio = 720), 'asistio');
select eliminar_turno((select id from turnos where fecha = (select lun from dia) + 15 and inicio = 600 and cliente_id = (select id from clientes where email = 'bob@test.com')));
reset role; select como('ana@test.com'); set role authenticated;
select igual((select count(*)::int from avisos), 0, 'otro cliente no ve avisos ajenos');
reset role; select como('bob@test.com'); set role authenticated;
select igual((select string_agg(tipo, ',' order by tipo) from avisos where visto_at is null), 'cancelada,movida', 'bob ve los dos avisos');
select igual((select inicio_antes || '>' || inicio from avisos where tipo = 'movida'), '660>720', 'aviso con horario viejo y nuevo');
select aviso_visto(id) from avisos;
select igual((select count(*)::int from avisos where visto_at is null), 0, 'avisos vistos');
reset role;
\echo AVISOS DE CAMBIOS OK

-- Reservar solo dentro de la membresía; al cancelar el día se cancela su libre (Sergio 21/12)
reset role; delete from turnos where cliente_id = (select id from clientes where email = 'bob@test.com');
update clientes set protocolo = 'longevidad', bloques = null, acumula = null, por_semana = null, extras = '[{"k":"sauna","label":"Sauna seco","res":["sauna"],"min":20}]', proximo_pago = (select lun from dia) + 9 where email = 'bob@test.com';
select como('bob@test.com'); set role authenticated;
select falla($$ select reservar('lon-1', (select lun from dia) + 10, 900) $$, 'La membresía vence');
select reservar('lon-1', (select lun from dia) + 9, 900);
select falla($$ select mover_turno((select id from turnos where estado = 'reservado' and oferta_id = 'lon-1'), (select lun from dia) + 10, 900) $$, 'La membresía vence');
select cancelar_turno((select id from turnos where estado = 'reservado' and oferta_id = 'lon-1'));
reset role; update clientes set proximo_pago = proximo_pago + 30 where email = 'bob@test.com'; select como('bob@test.com'); set role authenticated;
select reservar('lon-1', (select lun from dia) + 10, 900, null, array[1]); -- con el pago registrado, entra
select reservar(null, (select lun from dia) + 11, 900, null, '{}', (select id from libres where usado_en is null and semana = (select lun from dia) + 7));
select falla($$ select mover_turno((select id from turnos where estado = 'reservado' and oferta_id = 'libre'), (select lun from dia) + 15, 900) $$, 'misma semana');
select cancelar_turno((select id from turnos where estado = 'reservado' and oferta_id = 'lon-1'));
select igual((select count(*)::int from turnos where estado = 'reservado'), 0, 'al cancelar el día se cancela su libre');
select igual((select count(*)::int from libres where semana = (select lun from dia) + 7), 0, 'no queda ninguna libre');
-- Si ya hizo la libre, esa cuenta como la sesión del plan
select reservar('lon-1', (select lun from dia) + 10, 900, null, array[1]);
select reservar(null, (select lun from dia) + 11, 900, null, '{}', (select id from libres where usado_en is null and semana = (select lun from dia) + 7));
reset role; update turnos set estado = 'asistio' where oferta_id = 'libre' and estado = 'reservado'; select como('bob@test.com'); set role authenticated;
select cancelar_turno((select id from turnos where estado = 'reservado' and oferta_id = 'lon-1'));
select igual((select count(*)::int from turnos where del_plan and estado = 'asistio' and oferta_id = 'libre'), 1, 'la libre ya hecha cuenta como sesión');
select reservar('extra-0', (select lun from dia) + 4, 600);
select mover_turno((select id from turnos where estado = 'reservado' and oferta_id = 'extra-0'), (select lun from dia) + 14, 600);
select reservar('extra-0', (select lun from dia) + 4, 600);
select falla($$ select mover_turno((select id from turnos where estado = 'reservado' and oferta_id = 'extra-0' and fecha = (select lun from dia) + 4), (select lun from dia) + 15, 600) $$, 'ya está usada');
reset role;
\echo MEMBRESIA Y LIBRES OK

-- Niveles de acceso y registro de quién hizo qué (Sergio 21/12)
reset role; select como('sergio@test.com'); set role authenticated;
select igual(mi_nivel(), 'dueno', 'sergio sigue siendo dueño');
select igual(es_host() and es_editor() and es_dueno(), true, 'el dueño puede todo');
insert into hosts (email, nombre, nivel) values ('mira@test.com', 'Mira', 'ver'), ('recep@test.com', 'Recep', 'agenda'), ('socio@test.com', 'Socio', 'total');
insert into hosts (email) values ('sin@test.com');
select igual((select nivel from hosts where email = 'sin@test.com'), 'ver', 'sin elegir nivel: solo mirar');
select falla($$ insert into hosts (email, dueno) values ('otrodueno@test.com', true) $$, 'row-level security');
update hosts set nivel = 'ver', dueno = false where email = 'sergio@test.com';
delete from hosts where dueno;
select igual(mi_nivel(), 'dueno', 'el dueño no se puede sacar a sí mismo');
insert into textos (id, contenido) values ('sena_sueltas', 'Alias: simviosis') on conflict (id) do update set contenido = excluded.contenido;
insert into pagos (cliente_id, protocolo, monto) select id, 'longevidad', 1000 from clientes where email = 'ana@test.com';
insert into precios (id, monto) values ('longevidad', 5) on conflict (id) do update set monto = 5;
reset role;
update clientes set estado = 'activo', protocolo = null, sin_cargo = null where email in ('bob@test.com', 'c2@test.com');
create table px as select (select id from clientes where email = 'c2@test.com') c1, (select lun from dia) + 21 as f;
grant select on px to authenticated;
select como('mira@test.com'), como('recep@test.com'), como('socio@test.com'); -- crean su cuenta antes de vaciar el registro
delete from actividad;

-- Ningún host que no sea dueño lee fichas, motivos, pagos, precios de membresía, encuestas ni números; tampoco los toca
create function sin_datos() returns void language plpgsql as $$
begin
  perform igual((select count(*)::int from clientes where email <> mi_email()), 0, 'no lee fichas');
  perform igual((select count(*)::int from turnos where cliente_id is distinct from mi_cliente_id()), 0, 'no lee turnos directo');
  perform igual((select count(*)::int from pagos), 0, 'no lee pagos');
  perform igual((select count(*)::int from precios where id = 'longevidad'), 0, 'no lee precios de membresía');
  perform igual((select count(*)::int from encuestas where cliente_id is distinct from mi_cliente_id()), 0, 'no lee encuestas');
  perform igual((select count(*)::int from registros where cliente_id is distinct from mi_cliente_id()), 0, 'no lee registros');
  perform igual((select count(*)::int from hosts), 1, 'del equipo solo se ve a sí mismo');
  perform igual((select count(*)::int from actividad), 0, 'no lee el registro');
  perform igual(jsonb_array_length(equipo_clientes()) > 2, true, 've los nombres');
  perform igual(equipo_clientes()::text ~* '@test|celular|objetivos|sexo|nacimiento|sin_cargo|11 5555', false, 'sin datos personales');
  perform igual(jsonb_array_length(equipo_turnos(current_date - 400)) > 2, true, 've la agenda');
  perform igual(equipo_turnos(current_date - 400)::text like '%motivo%', false, 'sin motivos');
  perform falla('select resumen_diario(current_date)', 'Solo hosts');
  perform falla('select registrar_pago((select c1 from px), current_date)', 'Solo para hosts');
  perform falla('select borrar_cliente((select c1 from px))', 'Solo para hosts');
  perform falla($q$ insert into clientes (nombre) values ('x') $q$, 'row-level security');
  perform falla('insert into pagos (cliente_id, monto) select c1, 1 from px', 'row-level security');
  perform falla($q$ insert into hosts (email, nivel) values ('amigo@test.com', 'total') $q$, 'row-level security');
  perform falla($q$ insert into textos (id, contenido) values ('sena_sueltas', 'Alias: ajeno') on conflict (id) do update set contenido = excluded.contenido $q$, 'row-level security');
  perform falla($q$ insert into actividad (rol, accion) values ('dueno', 'x') $q$, 'permission denied');
  perform falla($q$ delete from actividad $q$, 'permission denied');
  update hosts set nivel = 'total'; update clientes set nombre = 'x' where email <> mi_email(); delete from pagos; delete from precios;
end $$;
grant execute on function sin_datos() to authenticated;

select como('mira@test.com'); set role authenticated;
select sin_datos();
select igual(mi_nivel(), 'ver', 'no se sube el nivel solo');
select igual(equipo_clientes()::text ~ 'protocolo|proximo_pago', false, 'quien solo mira ve el nombre, no el protocolo');
select falla($$ select reservar('t-luz', (select f from px), 600, (select c1 from px)) $$, 'habilitada');
select falla($$ select eliminar_turno((equipo_turnos(current_date)->0->>'id')::uuid) $$, 'Solo para hosts');
select falla($$ select marcar_turno((equipo_turnos(current_date)->0->>'id')::uuid, 'asistio') $$, 'Solo para hosts');
select falla($$ select cancelar_turno((equipo_turnos(current_date)->0->>'id')::uuid) $$, 'inexistente');
select falla($$ insert into bloqueos (fecha) values (current_date) $$, 'row-level security');
select falla($$ select guardar_protocolo('longevidad', '[]', 3) $$, 'Solo para hosts');

reset role; select como('recep@test.com'); set role authenticated;
select sin_datos();
select igual(mi_nivel(), 'agenda', 'recepción sigue en agenda');
select igual(equipo_clientes()::text ~ 'proximo_pago', true, 'recepción ve hasta cuándo está habilitado');
select igual((select cliente_id from reservar('t-luz', (select f from px), 600, (select c1 from px))), (select c1 from px), 'recepción da una sesión');
create temp table tx as select (x->>'id')::uuid id from jsonb_array_elements(equipo_turnos((select f from px), (select c1 from px))) x where x->>'fecha' = (select f from px)::text;
select poner_motivo((select id from tx), 'Dolor');
select igual((select motivo from mover_turno((select id from tx), (select f from px), 660)), null::text, 'al mover no ve el motivo');
select marcar_turno((select id from tx), 'asistio');
select eliminar_turno((select id from tx));
select cargar_hecha('t-luz', (select lun from dia) - 11, 600, (select c1 from px));
insert into bloqueos (fecha, recurso, inicio, fin) values ((select f from px), 'sauna', 600, 660);
delete from bloqueos where fecha = (select f from px);
insert into aperturas (fecha, inicio, fin) values ((select f from px), 780, 900);
delete from aperturas where fecha = (select f from px);
select falla($$ select guardar_protocolo('longevidad', '[]', 3) $$, 'Solo para hosts');
select falla($$ insert into textos (id, contenido) values ('franjas_pico', '9-12') on conflict (id) do update set contenido = excluded.contenido $$, 'row-level security');

reset role; select como('socio@test.com'); set role authenticated;
select sin_datos();
insert into textos (id, contenido) values ('franjas_pico', '9-13') on conflict (id) do update set contenido = excluded.contenido;
select guardar_protocolo('longevidad', (select jsonb_agg(jsonb_build_object('name', bloque, 'steps', pasos) order by orden) from ofertas where protocolo_id = 'longevidad'), 2);

-- Un cliente común no usa nada de esto
reset role; select como('bob@test.com'); set role authenticated;
select igual(mi_nivel(), null::text, 'bob no es del equipo');
select falla('select equipo_clientes()', 'Solo para el equipo');
select falla('select equipo_turnos(current_date)', 'Solo para el equipo');
select igual((select count(*)::int from actividad), 0, 'bob no lee el registro');
select reservar('t-luz', (select f from px) + 1, 600);
select cancelar_turno((select id from turnos where fecha = (select f from px) + 1));

reset role; select como('sergio@test.com'); set role authenticated;
select igual((select string_agg(accion, ' | ' order by id) from actividad where quien = 'recep@test.com'),
  'Reservó | Movió la sesión | Marcó que asistió | Eliminó la sesión | Cargó una sesión ya hecha | Bloqueó | Desbloqueó | Abrió un horario extra | Cerró un horario extra', 'qué hizo recepción');
select igual((select count(*)::int from actividad where quien = 'mira@test.com'), 0, 'mira no hizo nada');
select igual((select string_agg(accion || ': ' || detalle, ' | ' order by id) from actividad where quien = 'socio@test.com'),
  'Editó un texto: Horarios recomendados | Editó un protocolo estándar: Longevidad', 'qué hizo el socio');
select igual((select string_agg(accion, ' | ' order by id) from actividad where rol = 'cliente'), 'Reservó | Canceló', 'qué hizo bob');
select igual((select detalle like '%· del % 10:00 al % 11:00' from actividad where accion = 'Movió la sesión'), true, 'de cuándo a cuándo la movió');
update clientes set proximo_pago = current_date + 9 where email = 'ana@test.com';
select igual((select detalle like 'habilitado hasta %' from actividad where accion = 'Editó la ficha' order by id desc limit 1), true, 'qué cambió de la ficha');
update hosts set nivel = 'agenda' where email = 'mira@test.com';
delete from hosts where email in ('recep@test.com', 'sin@test.com');
reset role; select como('mira@test.com'); set role authenticated;
select igual(es_host(), true, 'mira pasó a agenda');
reset role; select como('recep@test.com'); set role authenticated;
select igual(mi_nivel(), null::text, 'recepción ya no entra');
select falla('select equipo_turnos(current_date)', 'Solo para el equipo');
reset role;
\echo NIVELES Y REGISTRO OK

-- Sergio 23/12: tope por período de 30 días = 4 × por semana, aunque toque 5 semanas; libres incluidas, 4.
reset role; select como('sergio@test.com'); set role authenticated;
insert into clientes (email, nombre, estado, protocolo, proximo_pago) values
  ('tope@test.com', 'Tope', 'activo', 'm-hiper-1', (select lun from dia) + 32),
  ('tope2@test.com', 'Tope Dos', 'activo', 'deporte-base', (select lun from dia) + 32);
create temp table tp as select (select id from clientes where email = 'tope@test.com') a, (select id from clientes where email = 'tope2@test.com') b;
grant select on tp to authenticated;
select reservar('m-hiper-1-s', (select lun from dia) + 2, 1140, (select a from tp));
select reservar('m-hiper-1-s', (select lun from dia) + 9, 1140, (select a from tp));
select reservar('m-hiper-1-s', (select lun from dia) + 16, 1140, (select a from tp));
select reservar('m-hiper-1-s', (select lun from dia) + 23, 1140, (select a from tp));
select falla($$ select reservar('m-hiper-1-s', (select lun from dia) + 30, 1140, (select a from tp)) $$, 'sesiones de tu mes');
select igual((select count(*)::int from turnos where cliente_id = (select a from tp) and estado <> 'cancelado'), 4, 'cámara 1x: 4 en el mes aunque toque 5 semanas');
select reservar('m-hiper-1-s', (select lun from dia) + 32, 1140, (select a from tp)); -- arranca el período siguiente
select falla($$ select mover_turno((select id from turnos where cliente_id = (select a from tp) and fecha = (select lun from dia) + 32), (select lun from dia) + 29, 1140) $$, 'sesiones en ese mes');
select reservar('extra-0', (select lun from dia) + 2, 1140, (select b from tp));
select reservar('extra-0', (select lun from dia) + 9, 1140, (select b from tp));
select reservar('extra-0', (select lun from dia) + 16, 1140, (select b from tp));
select reservar('extra-0', (select lun from dia) + 23, 1140, (select b from tp));
select falla($$ select reservar('extra-0', (select lun from dia) + 30, 1140, (select b from tp)) $$, 'esa sesión libre en tu mes');
reset role;
\echo TOPE MENSUAL OK

-- Sergio 24/12: el dueño reserva a cualquier hora; clientes y resto del equipo, no. Cupos y bloqueos valen igual.
reset role; select como('sergio@test.com'); set role authenticated;
insert into clientes (email, nombre, estado) values ('n1@test.com', 'N1', 'activo'), ('n2@test.com', 'N2', 'activo'), ('n3@test.com', 'N3', 'activo');
create temp table noche as select (select lun from dia) + 21 as l, (select id from clientes where email = 'n1@test.com') c1,
  (select id from clientes where email = 'n2@test.com') c2, (select id from clientes where email = 'n3@test.com') c3;
grant select on noche to authenticated;
select igual((reservar('t-hiper', (select l from noche), 0, (select c1 from noche))).inicio, 0, 'dueño a medianoche');
select igual((reservar('t-luz', (select l from noche), 780, (select c1 from noche))).inicio, 780, 'dueño al mediodía');
select igual((reservar('t-luz', (select l from noche) + 6, 600, (select c1 from noche))).inicio, 600, 'dueño un domingo');
select falla($$ select reservar('t-hiper', (select l from noche), 30, (select c2 from noche)) $$, 'Hiperbárica completo');
select falla($$ select reservar('t-luz', (select l from noche), 1440, (select c2 from noche)) $$, 'fuera de horario');
-- Pasa la medianoche: ocupa la cámara hasta las 00:40 del día siguiente
select igual((reservar('t-hiper', (select l from noche) + 2, 1410, (select c1 from noche))).fin, 1480, 'cruza la medianoche');
select falla($$ select reservar('t-hiper', (select l from noche) + 3, 30, (select c2 from noche)) $$, 'Hiperbárica completo');
select reservar('t-hiper', (select l from noche) + 3, 40, (select c2 from noche));
select falla($$ select reservar('t-hiper', (select l from noche) + 2, 1420, (select c3 from noche)) $$, 'Hiperbárica completo');
select igual((mover_turno((select id from turnos where fecha = (select l from noche) and inicio = 0), (select l from noche) + 1, 1380)).inicio, 1380, 'dueño mueve a las 23');
select igual((select fuera_horario from turnos where fecha = (select l from noche) + 1 and inicio = 1380), true, 'a las 23 no cuenta en Números');
select igual((mover_turno((select id from turnos where fecha = (select l from noche) + 1 and inicio = 1380), (select l from noche) + 1, 600)).fuera_horario, false, 'movida a las 10 cuenta');
select igual((reservar('t-luz', (select l from noche) + 1, 756, (select c2 from noche))).fuera_horario, false, 'hasta las 13 justo cuenta');
insert into bloqueos (fecha, recurso, dia_entero, inicio, fin) values ((select l from noche) + 4, 'all', true, 0, 1440);
select falla($$ select reservar('t-luz', (select l from noche) + 4, 0, (select c2 from noche)) $$, 'cerrado');
-- "Ya lo hice" sin hora respeta el horario normal también para el dueño (o avisa que no hay)
do $$ declare t turnos; begin
  t := cargar_hecha('t-botas', current_date - 7, null, (select c3 from noche));
  if not exists (select 1 from unnest(franjas(t.fecha)) f where t.inicio >= lower(f) and t.fin <= upper(f)) then raise exception 'FALLÓ: ya lo hice cayó a las %', t.inicio; end if;
exception when others then if sqlerrm not like '%cerrado%' then raise; end if; end $$;
update hosts set nivel = 'total' where email = 'socio@test.com';
reset role; select como('socio@test.com'); set role authenticated;
select igual(es_host(), true, 'socio agenda');
select falla($$ select reservar('t-luz', (select l from noche) + 1, 0, (select c2 from noche)) $$, 'fuera de horario');
select falla($$ select reservar('t-luz', (select l from noche) + 6, 600, (select c2 from noche)) $$, 'cerrado');
reset role; select como('bob@test.com'); set role authenticated;
select falla($$ select reservar('t-luz', (select l from noche) + 1, 0) $$, 'fuera de horario');
select falla($$ select reservar('t-luz', (select l from noche) + 6, 600) $$, 'cerrado');
reset role;
\echo DUEÑO SIN HORARIO OK

-- Sergio 26/12: sueltas sin cobrar para clientes con protocolo, solo el dueño.
reset role; select como('sergio@test.com'); set role authenticated;
create temp table sc as select id from clientes where email = 'tope2@test.com';
grant select on sc to authenticated;
create temp table sc_t as select (reservar('t-luz', (select lun from dia) + 3, 600, (select id from sc))).id suelta,
  (select t.id from turnos t where t.del_plan and t.estado <> 'cancelado' limit 1) plan;
grant select on sc_t to authenticated;
select igual((select sin_cargo from turnos where id = (select suelta from sc_t)), false, 'por defecto se cobra');
select turno_sin_cargo((select suelta from sc_t), true);
select igual((select sin_cargo from turnos where id = (select suelta from sc_t)), true, 'queda sin cobrar');
select igual((mover_turno((select suelta from sc_t), (select lun from dia) + 3, 660)).sin_cargo, true, 'al moverla sigue sin cobrar');
select igual((select count(*)::int from actividad where accion = 'Marcó la sesión sin cobrar'), 1, 'queda en el registro');
select falla($$ select turno_sin_cargo((select plan from sc_t), true) $$, 'es del protocolo');
reset role; select como('socio@test.com'); set role authenticated;
select falla($$ select turno_sin_cargo((select suelta from sc_t), false) $$, 'Solo el dueño');
select igual((select count(*)::int from jsonb_array_elements(equipo_turnos((select lun from dia))) x where x ? 'sin_cargo'), 0, 'el equipo no ve si se cobra');
reset role; select como('bob@test.com'); set role authenticated;
select falla($$ select turno_sin_cargo((select suelta from sc_t), false) $$, 'Solo el dueño');
update turnos set sin_cargo = false where id = (select suelta from sc_t);
reset role;
select igual((select sin_cargo from turnos where id = (select suelta from sc_t)), true, 'un cliente no lo cambia a mano');
\echo SUELTA SIN COBRAR OK

-- Sergio 26/12: vino pero no hizo alguna terapia: se saca, queda libre o no, y se puede volver a poner.
reset role; select como('sergio@test.com'); set role authenticated;
insert into clientes (email, nombre, estado, protocolo, proximo_pago) values ('nohizo@test.com', 'No Hizo', 'activo', 'deporte-base', (select lun from dia) + 29);
create temp table nh as select id as c, null::uuid as t, null::jsonb as pasos, null::jsonb as tramos, null::int as fin from clientes where email = 'nohizo@test.com';
grant all on nh to authenticated;
with r as (select (reservar((select id from ofertas where protocolo_id = 'deporte-base' order by orden limit 1), (select lun from dia) + 1, 1140, (select c from nh))) as x) update nh set t = (r.x).id, pasos = (r.x).pasos, tramos = (r.x).tramos, fin = (r.x).fin from r;
select igual((select jsonb_array_length(pasos) >= 3 from nh), true, 'el día tiene 3 terapias o más');
select falla($$ select terapia_no_hecha((select t from nh), 1, true, true) $$, 'a la que vino');
select marcar_turno((select t from nh), 'asistio');
select terapia_no_hecha((select t from nh), 1, true, true);
select igual((select pasos from turnos where id = (select t from nh)), (select pasos - 1 from nh), 'sacó la del medio');
select igual((select tramos from turnos where id = (select t from nh)), (select tramos - 1 from nh), 'las demás no cambian de hora');
select igual((select paso from libres where origen = (select t from nh)), (select pasos->1 from nh), 'quedó libre');
select igual((select count(*)::int from turnos where cliente_id = (select c from nh) and del_plan), 1, 'sigue contando una sesión');
select terapia_no_hecha((select t from nh), 0, true, false);
select igual((select count(*)::int from libres where origen = (select t from nh)), 1, 'sacada sin recuperar no queda libre');
select falla($$ select marcar_turno((select t from nh), 'ausente') $$, 'volvé a ponerla');
select falla($$ select terapia_no_hecha((select t from nh), 99, true) $$, 'no es de la sesión');
-- con la libre ya reservada no se puede volver a poner
create temp table nh_l as select (reservar(null, (select lun from dia) + 3, 1140, (select c from nh), '{}', (select id from libres where origen = (select t from nh)))).id;
grant select on nh_l to authenticated;
select falla($$ select terapia_no_hecha((select t from nh), 1, false) $$, 'Ya reservó esa terapia libre');
select marcar_turno((select id from nh_l), 'asistio');
select falla($$ select terapia_no_hecha((select id from nh_l), 0, true) $$, 'única terapia');
select eliminar_turno((select id from nh_l));
select terapia_no_hecha((select t from nh), 1, false);
select terapia_no_hecha((select t from nh), 0, false);
select igual((select pasos from turnos where id = (select t from nh)), (select pasos from nh), 'vuelve a estar completa');
select igual((select tramos from turnos where id = (select t from nh)), (select tramos from nh), 'con los mismos horarios');
select igual((select no_hechas from turnos where id = (select t from nh)), '[]'::jsonb, 'sin terapias sacadas');
select igual((select count(*)::int from libres where origen = (select t from nh)), 0, 'y sin la libre');
select igual((select count(*)::int from actividad where accion = 'Sacó una terapia que no hizo'), 2, 'queda en el registro');
reset role; select como('bob@test.com'); set role authenticated;
select falla($$ select terapia_no_hecha((select t from nh), 0, true) $$, 'Solo para hosts');
reset role;
\echo TERAPIA NO HECHA OK

-- Ocupación y motivo de baja (30/12)
select como('mb1@test.com'), como('mb2@test.com'), como('mb3@test.com');
select como('mb1@test.com'); set role authenticated;
select falla($$ select guardar_mis_datos('Mora Baja', '1990-01-01', '11 5555', array['dormir'], true, 'google', null, 'mujer', true, 'no', 'astronauta', null, '2026-12-30') $$, 'ocupacion');
select guardar_mis_datos('Mora Baja', '1990-01-01', '11 5555', array['dormir'], true, 'google', null, 'mujer', true, 'no', 'otro', ' Música ', '2026-12-30');
select igual((select ocupacion || ':' || ocupacion_otro from clientes where id = mi_cliente_id()), 'otro:Música', 'guarda a qué se dedica');
reset role; select como('mb2@test.com'); set role authenticated;
select guardar_mis_datos(p_nombre => 'Mateo Baja', p_nacimiento => '1990-01-01', p_celular => '11 5555', p_objetivos => array['dormir'], p_acepta => true, p_conocio => 'google', p_sexo => 'hombre', p_entrena => 'no');
select igual((select ocupacion from clientes where id = mi_cliente_id()), null::text, 'una app vieja sin la pregunta sigue andando');
-- cliente de antes: ya había aceptado, así que no se le guarda nada nuevo
reset role; update clientes set estado = 'baja', baja_at = now(), sexo = null where email = 'mb2@test.com';
select como('mb2@test.com'); set role authenticated;
select guardar_mis_datos('Mateo Baja', '1990-01-01', '11 5555', array['dormir'], true, 'google', null, 'hombre', true, 'no', 'empleado', null, '2026-12-30');
select igual((select coalesce(ocupacion, '') || coalesce(acepto_version, '') from clientes where id = mi_cliente_id()), '', 'a uno de antes no se le guarda la ocupación');
select falla($$ select contar_baja('precio') $$, 'Primero aceptá');
select aceptar_legales('2026-12-30');
select contar_baja('precio');
select igual((select motivo from bajas), 'precio', 'uno de antes cuenta el motivo después de aceptar');
select igual((select ocupacion from clientes where id = mi_cliente_id()), null::text, 'y sigue sin ocupación');
reset role; delete from bajas; update clientes set acepto_version = null where email = 'mb2@test.com';
select como('sergio@test.com'); set role authenticated;
select contar_baja('tiempo', null, (select id from clientes where email = 'mb2@test.com')); -- el dueño lo anota de cualquiera
reset role; delete from bajas;
reset role;
create temp table mb as select (select id from clientes where email = 'mb1@test.com') a, (select id from clientes where email = 'mb2@test.com') b;
grant select on mb to authenticated;
update clientes set estado = 'activo', protocolo = 'longevidad', proximo_pago = ahora_ar()::date + 10 where id in ((select a from mb), (select b from mb));
update clientes set acepto_version = '2026-12-30' where id = (select b from mb); -- de acá en más, como alguien nuevo
select como('mb1@test.com'); set role authenticated;
select falla($$ select contar_baja('precio') $$, 'sigue activa');
select falla($$ select contar_baja('precio', null, (select b from mb)) $$, 'Solo para hosts');
select falla($$ insert into bajas (cliente_id, desde, motivo, origen) values (mi_cliente_id(), current_date, 'precio', 'cliente') $$, 'row-level security');
reset role; select como('sergio@test.com'); set role authenticated;
update clientes set estado = 'baja', baja_at = now() where id = (select a from mb);
select contar_baja('precio', 'dijo que está caro', (select a from mb));
select igual((select count(*)::int from bajas), 1, 'el dueño lo ve');
reset role; select como('mb1@test.com'); set role authenticated;
select igual((select count(*)::int from bajas), 0, 'el cliente no ve lo que anotó el dueño');
select falla($$ select contar_baja('cualquiera') $$, 'motivo');
select contar_baja('tiempo'); select contar_baja('horarios', '  Salgo tarde ');
select igual((select motivo || ':' || detalle from bajas), 'horarios:Salgo tarde', 've lo suyo y lo puede cambiar');
reset role; select como('mb2@test.com'); set role authenticated;
select igual((select count(*)::int from bajas), 0, 'no ve las ajenas');
reset role; update clientes set proximo_pago = ahora_ar()::date - 3 where id = (select b from mb);
select como('mb2@test.com'); set role authenticated;
select contar_baja('distancia'); -- venció y no renueva
select igual((select desde from bajas), ahora_ar()::date - 3, 'cuenta desde el vencimiento');
select cerrar_mi_cuenta('otro', 'Me voy del país');
reset role;
select igual((select count(*)::int from clientes where id = (select b from mb)), 0, 'cuenta borrada');
select igual((select count(*)::int from auth.users where email = 'mb2@test.com'), 0, 'usuario borrado');
select igual((select count(*)::int from bajas where origen = 'cuenta' and cliente_id is null and socio and detalle = 'Me voy del país'), 1, 'queda el motivo sin nombre');
select igual((select count(*)::int from bajas where cliente_id is distinct from (select a from mb)), 1, 'y nada más de esa persona');
select como('recep@test.com'); set role authenticated;
select igual((select count(*)::int from bajas), 0, 'el equipo no lo ve');
reset role;
\echo OCUPACION Y BAJAS OK
-- uno de antes que borra su cuenta: si contesta, queda sin nombre
select como('mb3@test.com'); set role authenticated;
select cerrar_mi_cuenta('precio', 'texto');
reset role;
select igual((select count(*)::int from bajas where origen = 'cuenta'), 2, 'el motivo de uno de antes, sin nombre');
select igual((select count(*)::int from auth.users where email = 'mb3@test.com'), 0, 'y la cuenta se borró');
\echo PARA TODOS OK
