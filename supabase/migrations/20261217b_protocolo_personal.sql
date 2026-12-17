-- 17/12 (2): protocolo personal por cliente, sesiones libres semanales de cada protocolo y lista de espera.
-- Para una base que ya tiene schema.sql y 20261217_membresias.sql. Se puede correr más de una vez.
-- Protocolo personal por cliente: el host ajusta días, terapias y minutos, y cuántas veces por semana.
alter table public.clientes add column if not exists bloques jsonb;
alter table public.clientes add column if not exists por_semana int check (por_semana between 1 and 7);
-- Sesiones libres semanales que trae cada protocolo (se renuevan cada lunes, no se acumulan).
alter table public.protocolos add column if not exists extras jsonb not null default '[]'::jsonb;
alter table public.clientes add column if not exists extras jsonb; -- null = las del protocolo

-- Valida y rearma un paso desde su terapia (k): nadie puede inventar equipos o cupos desde el celular.
create or replace function public.normalizar_paso(st jsonb) returns jsonb
language plpgsql immutable as $$
declare m int := (st->>'min')::int; k text := st->>'k';
begin
  if m is null or m not between 1 and 180 then raise exception 'Minutos inválidos'; end if;
  return case k
    when 'hiper' then jsonb_build_object('k', k, 'label', 'Cámara hiperbárica', 'res', '["hiper"]'::jsonb, 'min', m)
    when 'luz' then jsonb_build_object('k', k, 'label', 'Luz roja', 'res', '["luz"]'::jsonb, 'min', m)
    when 'botas' then jsonb_build_object('k', k, 'label', 'Botas de compresión', 'res', '["botas"]'::jsonb, 'min', m)
    when 'sauna' then jsonb_build_object('k', k, 'label', 'Sauna seco', 'res', '["sauna"]'::jsonb, 'min', m)
    when 'crio' then jsonb_build_object('k', k, 'label', 'Crioterapia', 'res', '["crio"]'::jsonb, 'min', m)
    when 'contraste' then jsonb_build_object('k', k, 'label', 'Contraste', 'res', '["sauna","crio"]'::jsonb, 'min', m)
  end;
end $$;

create or replace function public.normalizar_pasos(a jsonb, maximo int) returns jsonb
language plpgsql immutable as $$
declare st jsonb; out jsonb := '[]'::jsonb; n jsonb;
begin
  if a is null or a = 'null'::jsonb then return null; end if;
  if jsonb_typeof(a) <> 'array' or jsonb_array_length(a) > maximo then raise exception 'Demasiadas terapias'; end if;
  for st in select * from jsonb_array_elements(a) loop
    n := normalizar_paso(st);
    if n is null then raise exception 'Terapia desconocida: %', st->>'k'; end if;
    out := out || jsonb_build_array(n);
  end loop;
  return out;
end $$;

create or replace function public.normalizar_bloques(b jsonb) returns jsonb
language plpgsql immutable as $$
declare blk jsonb; out jsonb := '[]'::jsonb;
begin
  if b is null or b = 'null'::jsonb then return null; end if;
  if jsonb_typeof(b) <> 'array' or jsonb_array_length(b) not between 1 and 7 then raise exception 'El protocolo tiene que tener entre 1 y 7 días'; end if;
  for blk in select * from jsonb_array_elements(b) loop
    if jsonb_typeof(blk->'steps') <> 'array' or jsonb_array_length(blk->'steps') = 0 then raise exception 'Cada día tiene que tener al menos una terapia'; end if;
    out := out || jsonb_build_array(jsonb_build_object('name', left(coalesce(nullif(trim(blk->>'name'), ''), 'Día ' || (jsonb_array_length(out) + 1)), 40),
      'steps', normalizar_pasos(blk->'steps', 8)));
  end loop;
  return out;
end $$;

create or replace function public.al_guardar_cliente() returns trigger
language plpgsql as $$
begin
  new.bloques := public.normalizar_bloques(new.bloques);
  new.extras := public.normalizar_pasos(new.extras, 10);
  return new;
end $$;
drop trigger if exists al_guardar_cliente on public.clientes;
create trigger al_guardar_cliente before insert or update of bloques, extras on public.clientes
  for each row execute function public.al_guardar_cliente();

create or replace function public.reservar(
  p_oferta text, p_fecha date, p_inicio int,
  p_cliente uuid default null, p_omitir int[] default '{}', p_libre uuid default null
) returns public.turnos
language plpgsql security definer set search_path = public as $$
declare
  v_host boolean := es_host();
  cid uuid := coalesce(case when v_host then p_cliente end, mi_cliente_id());
  c clientes; o ofertas; l libres;
  v_src jsonb; v_bloque text;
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
  elsif p_oferta ~ '^extra-[0-9]+$' then
    -- Sesión libre semanal incluida en el protocolo: una por semana cada una, no se acumula.
    if c.protocolo is null then raise exception 'No tenés sesiones libres incluidas'; end if;
    v_src := coalesce(c.extras, (select extras from protocolos where id = c.protocolo)) -> substring(p_oferta from 7)::int;
    if v_src is null then raise exception 'Esa sesión libre no existe'; end if;
    if exists (select 1 from turnos where cliente_id = cid and oferta_id = p_oferta and estado <> 'cancelado' and semana(fecha) = semana(p_fecha)) then
      raise exception 'Ya usaste esa sesión libre esa semana';
    end if;
    v_pasos := jsonb_build_array(v_src); v_plan := false;
    v_nombre := (v_src->>'label') || ' · libre de la semana';
  else
    if p_oferta ~ '^mio-[0-9]+$' then
      -- Día del protocolo personal que armó el host.
      if c.bloques is null or c.protocolo is null then raise exception 'No tenés un protocolo personal'; end if;
      v_src := c.bloques -> substring(p_oferta from 5)::int;
      if v_src is null then raise exception 'Ese día de tu protocolo no existe'; end if;
      v_plan := true; v_bloque := v_src->>'name'; v_src := v_src->'steps';
    else
      select * into o from ofertas where id = p_oferta;
      if o.id is null then raise exception 'Terapia inexistente'; end if;
      v_plan := o.protocolo_id is not null;
      if v_plan and o.protocolo_id is distinct from c.protocolo then raise exception 'Ese bloque no es de tu protocolo'; end if;
      v_src := o.pasos; v_bloque := o.bloque;
    end if;
    select coalesce(jsonb_agg(x order by i), '[]'::jsonb) into v_pasos
      from jsonb_array_elements(v_src) with ordinality e(x, i) where not ((i - 1)::int = any(p_omitir));
    select coalesce(jsonb_agg(x order by i), '[]'::jsonb) into v_omitidos
      from jsonb_array_elements(v_src) with ordinality e(x, i) where (i - 1)::int = any(p_omitir);
    if jsonb_array_length(v_pasos) = 0 then raise exception 'Elegí al menos una terapia del bloque'; end if;
    if jsonb_array_length(v_omitidos) > 0 and not v_plan then raise exception 'Solo se pueden destildar terapias de un bloque'; end if;
    v_nombre := case when v_plan then (select p.nombre from protocolos p where id = c.protocolo) || ' · ' || v_bloque else o.nombre end;
  end if;

  perform trabar_dia(p_fecha);
  v_max := coalesce(c.por_semana, (select por_semana from protocolos where id = c.protocolo), 3);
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
  v_max := coalesce((select coalesce(c.por_semana, p.por_semana) from clientes c left join protocolos p on p.id = c.protocolo where c.id = t.cliente_id), 3);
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
update public.protocolos set extras = normalizar_pasos('[{"k":"sauna","min":20},{"k":"botas","min":20}]'::jsonb, 10) where id = 'longevidad';
update public.protocolos set extras = normalizar_pasos('[{"k":"botas","min":30},{"k":"botas","min":30},{"k":"sauna","min":20}]'::jsonb, 10) where id = 'deporte';
update public.protocolos set extras = normalizar_pasos('[{"k":"sauna","min":20},{"k":"sauna","min":20},{"k":"botas","min":20},{"k":"botas","min":20}]'::jsonb, 10) where id = 'estetica';
update public.protocolos set extras = normalizar_pasos('[{"k":"sauna","min":20}]'::jsonb, 10) where id = 'deporte-base';

-- Lista de espera: el cliente pide que le avisen si se libera lugar ese día para esa terapia/bloque.
create table if not exists public.espera (
  id uuid primary key default gen_random_uuid(),
  cliente_id uuid not null references public.clientes(id) on delete cascade,
  fecha date not null,
  oferta_id text not null,
  nombre text not null,
  pasos jsonb not null,
  omitir int[] not null default '{}',
  created_at timestamptz not null default now()
);
alter table public.espera enable row level security;
drop policy if exists "ver espera" on public.espera;
drop policy if exists "anotarse en espera" on public.espera;
drop policy if exists "salir de espera" on public.espera;
create policy "ver espera" on public.espera for select using (cliente_id = mi_cliente_id() or es_host());
create policy "anotarse en espera" on public.espera for insert with check (cliente_id = mi_cliente_id() or es_host());
create policy "salir de espera" on public.espera for delete using (cliente_id = mi_cliente_id() or es_host());
