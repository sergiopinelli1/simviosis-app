-- 17/12: membresías por terapia (cámara 1/2/3 por semana; resto 3/5), protocolo base de
-- rendimiento deportivo (sin cámara) y límite semanal por protocolo.
-- Para una base que ya tiene schema.sql aplicado. Se puede correr más de una vez.
alter table public.protocolos add column if not exists por_semana int not null default 3 check (por_semana between 1 and 7);

create or replace function public.reservar(
  p_oferta text, p_fecha date, p_inicio int,
  p_cliente uuid default null, p_omitir int[] default '{}', p_libre uuid default null
) returns public.turnos
language plpgsql security definer set search_path = public as $$
declare
  v_host boolean := es_host();
  cid uuid := coalesce(case when v_host then p_cliente end, mi_cliente_id());
  c clientes; o ofertas; l libres;
  v_pasos jsonb; v_omitidos jsonb := '[]'::jsonb; v_tramos jsonb; v_plan boolean; v_motivo text; t turnos; v_nombre text; v_max int;
begin
  select * into c from clientes where id = cid;
  if c.id is null then raise exception 'No encontramos la ficha del cliente'; end if;
  if c.estado <> 'activo' then raise exception 'La cuenta todavía no está habilitada para reservar'; end if;
  if c.protocolo is not null and c.proximo_pago is not null and c.proximo_pago < ahora_ar()::date then
    raise exception 'Membresía vencida: hay que registrar el pago para volver a reservar';
  end if;
  if not v_host and minutos_hasta(p_fecha, p_inicio) < 0 then raise exception 'Ese horario ya pasó'; end if;

  if p_libre is not null then
    select * into l from libres where id = p_libre and cliente_id = cid and usado_en is null for update;
    if l.id is null then raise exception 'Esa terapia libre ya no está disponible'; end if;
    if semana(p_fecha) <> l.semana then raise exception 'La terapia libre se usa en la misma semana'; end if;
    v_pasos := jsonb_build_array(l.paso); v_plan := false;
    v_nombre := (l.paso->>'label') || ' · libre de tu bloque';
  else
    select * into o from ofertas where id = p_oferta;
    if o.id is null then raise exception 'Terapia inexistente'; end if;
    v_plan := o.protocolo_id is not null;
    if v_plan and o.protocolo_id is distinct from c.protocolo then raise exception 'Ese bloque no es de tu protocolo'; end if;
    select coalesce(jsonb_agg(x order by i), '[]'::jsonb) into v_pasos
      from jsonb_array_elements(o.pasos) with ordinality e(x, i) where not ((i - 1)::int = any(p_omitir));
    select coalesce(jsonb_agg(x order by i), '[]'::jsonb) into v_omitidos
      from jsonb_array_elements(o.pasos) with ordinality e(x, i) where (i - 1)::int = any(p_omitir);
    if jsonb_array_length(v_pasos) = 0 then raise exception 'Elegí al menos una terapia del bloque'; end if;
    if jsonb_array_length(v_omitidos) > 0 and not v_plan then raise exception 'Solo se pueden destildar terapias de un bloque'; end if;
    v_nombre := case when v_plan then (select p.nombre from protocolos p where id = o.protocolo_id) || ' · ' || o.bloque else o.nombre end;
  end if;

  perform trabar_dia(p_fecha);
  v_max := coalesce((select por_semana from protocolos where id = c.protocolo), 3);
  if v_plan and (select count(*) from turnos where cliente_id = cid and del_plan and estado <> 'cancelado'
               and semana(fecha) = semana(p_fecha)) >= v_max then
    raise exception 'Ya usaste las % sesiones de esa semana', v_max;
  end if;
  v_tramos := armar_tramos(v_pasos, p_inicio);
  v_motivo := chequear(p_fecha, v_tramos);
  if v_motivo is not null then raise exception 'Ese horario ya no está disponible (%)', v_motivo; end if;

  insert into turnos (cliente_id, fecha, inicio, fin, oferta_id, nombre, del_plan, pasos, tramos)
  values (cid, p_fecha, p_inicio, (v_tramos->-1->>'end')::int, coalesce(p_oferta, 'libre'), v_nombre, v_plan, v_pasos, v_tramos)
  returning * into t;

  if l.id is not null then update libres set usado_en = t.id where id = l.id; end if;
  insert into libres (cliente_id, semana, paso, origen)
    select cid, semana(p_fecha), x, t.id from jsonb_array_elements(v_omitidos) x;
  return t;
end $$;

create or replace function public.mover_turno(p_id uuid, p_fecha date, p_inicio int) returns public.turnos
language plpgsql security definer set search_path = public as $$
declare v_host boolean := es_host(); t turnos; v_tramos jsonb; v_motivo text; v_max int;
begin
  select * into t from turnos where id = p_id;
  if t.id is null or (not v_host and t.cliente_id is distinct from mi_cliente_id()) then raise exception 'Turno inexistente'; end if;
  if t.estado <> 'reservado' and not v_host then raise exception 'Ese turno ya no se puede cambiar'; end if;
  if not v_host and minutos_hasta(t.fecha, t.inicio) < 120 then
    raise exception 'Faltan menos de 2 horas: ya no se puede cambiar';
  end if;
  if not v_host and minutos_hasta(p_fecha, p_inicio) < 0 then raise exception 'Ese horario ya pasó'; end if;
  v_max := coalesce((select p.por_semana from clientes c join protocolos p on p.id = c.protocolo where c.id = t.cliente_id), 3);
  if t.del_plan and semana(p_fecha) <> semana(t.fecha) and (select count(*) from turnos where cliente_id = t.cliente_id
      and del_plan and estado <> 'cancelado' and semana(fecha) = semana(p_fecha)) >= v_max then
    raise exception 'Ya hay % sesiones en esa semana', v_max;
  end if;
  perform trabar_dia(least(p_fecha, t.fecha));
  perform trabar_dia(greatest(p_fecha, t.fecha));
  v_tramos := armar_tramos(t.pasos, p_inicio);
  v_motivo := chequear(p_fecha, v_tramos, t.id);
  if v_motivo is not null then raise exception 'No entra en ese horario (%)', v_motivo; end if;
  update turnos set fecha = p_fecha, inicio = p_inicio, fin = (v_tramos->-1->>'end')::int, tramos = v_tramos
    where id = p_id returning * into t;
  return t;
end $$;

insert into public.protocolos (id, nombre, nombre_largo, orden, por_semana) values
  ('deporte-base', 'Rendimiento deportivo base', 'Rendimiento deportivo base (sin cámara)', 7, 3),
  ('m-hiper-1', 'Cámara hiperbárica', 'Cámara hiperbárica · 1x por semana', 8, 1),
  ('m-hiper-2', 'Cámara hiperbárica', 'Cámara hiperbárica · 2x por semana', 9, 2),
  ('m-hiper-3', 'Cámara hiperbárica', 'Cámara hiperbárica · 3x por semana', 10, 3),
  ('m-luz-3', 'Luz roja', 'Luz roja · 3x por semana', 11, 3),
  ('m-luz-5', 'Luz roja', 'Luz roja · 5x por semana', 12, 5),
  ('m-sauna-3', 'Sauna seco', 'Sauna seco · 3x por semana', 13, 3),
  ('m-sauna-5', 'Sauna seco', 'Sauna seco · 5x por semana', 14, 5),
  ('m-botas-3', 'Compresión', 'Compresión · 3x por semana', 15, 3),
  ('m-botas-5', 'Compresión', 'Compresión · 5x por semana', 16, 5),
  ('m-crio-3', 'Crioterapia', 'Crioterapia · 3x por semana', 17, 3),
  ('m-crio-5', 'Crioterapia', 'Crioterapia · 5x por semana', 18, 5),
  ('m-contraste-3', 'Terapia de contraste', 'Terapia de contraste · 3x por semana', 19, 3),
  ('m-contraste-5', 'Terapia de contraste', 'Terapia de contraste · 5x por semana', 20, 5)
on conflict (id) do nothing;
insert into public.ofertas (id, protocolo_id, nombre, bloque, pasos, orden) values
  ('dpb-1', 'deporte-base', 'Rendimiento deportivo base · Día 1', 'Día 1', '[{"k":"sauna","label":"Sauna seco","res":["sauna"],"min":20},{"k":"crio","label":"Crioterapia","res":["crio"],"min":5},{"k":"luz","label":"Luz roja","res":["luz"],"min":24}]'::jsonb, 18),
  ('dpb-2', 'deporte-base', 'Rendimiento deportivo base · Día 2', 'Día 2', '[{"k":"sauna","label":"Sauna seco","res":["sauna"],"min":20},{"k":"crio","label":"Crioterapia","res":["crio"],"min":5},{"k":"botas","label":"Botas de compresión","res":["botas"],"min":20}]'::jsonb, 19),
  ('dpb-3', 'deporte-base', 'Rendimiento deportivo base · Día 3', 'Día 3', '[{"k":"luz","label":"Luz roja","res":["luz"],"min":24},{"k":"sauna","label":"Sauna seco","res":["sauna"],"min":20},{"k":"botas","label":"Botas de compresión","res":["botas"],"min":20}]'::jsonb, 20),
  ('m-hiper-1-s', 'm-hiper-1', 'Cámara hiperbárica · Membresía', 'Membresía', '[{"k":"hiper","label":"Cámara hiperbárica","res":["hiper"],"min":70}]'::jsonb, 21),
  ('m-hiper-2-s', 'm-hiper-2', 'Cámara hiperbárica · Membresía', 'Membresía', '[{"k":"hiper","label":"Cámara hiperbárica","res":["hiper"],"min":70}]'::jsonb, 22),
  ('m-hiper-3-s', 'm-hiper-3', 'Cámara hiperbárica · Membresía', 'Membresía', '[{"k":"hiper","label":"Cámara hiperbárica","res":["hiper"],"min":70}]'::jsonb, 23),
  ('m-luz-3-s', 'm-luz-3', 'Luz roja · Membresía', 'Membresía', '[{"k":"luz","label":"Luz roja","res":["luz"],"min":24}]'::jsonb, 24),
  ('m-luz-5-s', 'm-luz-5', 'Luz roja · Membresía', 'Membresía', '[{"k":"luz","label":"Luz roja","res":["luz"],"min":24}]'::jsonb, 25),
  ('m-sauna-3-s', 'm-sauna-3', 'Sauna seco · Membresía', 'Membresía', '[{"k":"sauna","label":"Sauna seco","res":["sauna"],"min":30}]'::jsonb, 26),
  ('m-sauna-5-s', 'm-sauna-5', 'Sauna seco · Membresía', 'Membresía', '[{"k":"sauna","label":"Sauna seco","res":["sauna"],"min":30}]'::jsonb, 27),
  ('m-botas-3-s', 'm-botas-3', 'Compresión · Membresía', 'Membresía', '[{"k":"botas","label":"Botas de compresión","res":["botas"],"min":20}]'::jsonb, 28),
  ('m-botas-5-s', 'm-botas-5', 'Compresión · Membresía', 'Membresía', '[{"k":"botas","label":"Botas de compresión","res":["botas"],"min":20}]'::jsonb, 29),
  ('m-crio-3-s', 'm-crio-3', 'Crioterapia · Membresía', 'Membresía', '[{"k":"crio","label":"Crioterapia","res":["crio"],"min":10}]'::jsonb, 30),
  ('m-crio-5-s', 'm-crio-5', 'Crioterapia · Membresía', 'Membresía', '[{"k":"crio","label":"Crioterapia","res":["crio"],"min":10}]'::jsonb, 31),
  ('m-contraste-3-s', 'm-contraste-3', 'Terapia de contraste · Membresía', 'Membresía', '[{"k":"contraste","label":"Contraste","res":["sauna","crio"],"min":25}]'::jsonb, 32),
  ('m-contraste-5-s', 'm-contraste-5', 'Terapia de contraste · Membresía', 'Membresía', '[{"k":"contraste","label":"Contraste","res":["sauna","crio"],"min":25}]'::jsonb, 33)
on conflict (id) do nothing;
