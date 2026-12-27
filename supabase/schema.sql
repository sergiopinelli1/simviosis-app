-- =====================================================================
-- Simviosis · base de datos de turnos (Supabase / Postgres)
--
-- Cómo usarlo: en Supabase, abrí "SQL Editor" → "New query", pegá TODO
-- este archivo y tocá "Run". Se puede correr una sola vez en un
-- proyecto nuevo.
--
-- Las reglas de negocio (cupos, horarios, bloqueos, límite semanal,
-- membresía vencida, cambios con 2 h de anticipación) se validan acá,
-- en el servidor, para que nadie pueda saltearlas desde el celular.
-- =====================================================================

-- ---------- Catálogo ----------
create table public.recursos (
  id text primary key,
  nombre text not null,
  corto text not null,
  cupo int not null check (cupo > 0),
  color text not null
);

create table public.protocolos (
  id text primary key,
  nombre text not null,
  nombre_largo text not null,
  orden int not null default 0,
  por_semana int not null default 3 check (por_semana between 1 and 7) -- sesiones del plan por semana
);

-- Una oferta es una terapia suelta (protocolo_id null) o un bloque de un protocolo.
-- pasos: [{ "k": "luz", "label": "Luz roja", "res": ["luz"], "min": 24 }, ...]
create table public.ofertas (
  id text primary key,
  protocolo_id text references public.protocolos(id),
  nombre text not null,
  bloque text,
  pasos jsonb not null,
  orden int not null default 0
);

-- ---------- Personas ----------
create table public.hosts (
  email text primary key check (email = lower(email)),
  nombre text,
  dueno boolean not null default false,
  created_at timestamptz not null default now()
);

-- estado: nuevo (recién registrado, sin elegir) · invitado · pendiente (pidió alta) · activo
-- protocolo null + activo = terapias sueltas
create table public.clientes (
  id uuid primary key default gen_random_uuid(),
  user_id uuid unique references auth.users(id) on delete set null,
  email text unique check (email = lower(email)),
  nombre text,
  edad int check (edad between 1 and 120),
  celular text,
  estado text not null default 'nuevo' check (estado in ('nuevo', 'invitado', 'pendiente', 'activo', 'baja')),
  baja_at timestamptz, -- cuándo el host lo dio de baja (la ficha queda)
  protocolo text references public.protocolos(id),
  pedido text, -- lo que pidió al registrarse: id de protocolo o 'sueltas'
  proximo_pago date,
  inicio_membresia date, -- inicio de la membresía (editable por el host)
  fecha_nacimiento date,
  objetivos text[] check (objetivos <@ array['bienestar', 'longevidad', 'estetica', 'deporte', 'dolores', 'cirugia', 'competicion']::text[]),
  como_nos_conocio text check (como_nos_conocio in ('recomendacion', 'publicacion_instagram', 'instagram', 'ia', 'google', 'local', 'profesional', 'anuncio_instagram', 'anuncio_facebook', 'anuncio_google', 'otro')),
  como_nos_conocio_otro text,
  sexo text check (sexo in ('hombre', 'mujer')),
  acepta_promos boolean, -- acepta recibir promociones (casilla al registrarse)
  acepto_terminos_at timestamptz,
  created_at timestamptz not null default now()
);

-- ---------- Agenda ----------
create table public.bloqueos (
  id uuid primary key default gen_random_uuid(),
  fecha date not null,
  recurso text not null default 'all', -- 'all' o id de recurso
  inicio int not null default 0,        -- minutos desde 00:00
  fin int not null default 1440,
  dia_entero boolean not null default false,
  motivo text,
  created_at timestamptz not null default now(),
  check (fin > inicio)
);

create table public.turnos (
  id uuid primary key default gen_random_uuid(),
  cliente_id uuid not null references public.clientes(id) on delete cascade,
  fecha date not null,
  inicio int not null,
  fin int not null,
  oferta_id text not null,
  nombre text not null,
  del_plan boolean not null default false,
  estado text not null default 'reservado' check (estado in ('reservado', 'asistio', 'ausente', 'cancelado')),
  pasos jsonb not null,
  tramos jsonb not null, -- [{ k, label, res, start, end }]
  created_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create index turnos_fecha on public.turnos (fecha) where estado <> 'cancelado';
create index turnos_cliente on public.turnos (cliente_id, fecha);

-- Terapias que el cliente destildó de un bloque: quedan libres para esa semana.
create table public.libres (
  id uuid primary key default gen_random_uuid(),
  cliente_id uuid not null references public.clientes(id) on delete cascade,
  semana date not null, -- lunes de la semana
  paso jsonb not null,
  origen uuid references public.turnos(id) on delete cascade,
  usado_en uuid references public.turnos(id) on delete set null,
  created_at timestamptz not null default now()
);

-- Registro personal de terapias (cronómetro), también para invitados.
create table public.registros (
  id uuid primary key default gen_random_uuid(),
  cliente_id uuid not null references public.clientes(id) on delete cascade,
  terapia text not null,
  fecha date not null,
  hora int not null,
  segundos int not null check (segundos > 0),
  temperatura jsonb,
  created_at timestamptz not null default now()
);

-- =====================================================================
-- Funciones de ayuda
-- =====================================================================
create or replace function public.ahora_ar() returns timestamp
language sql stable as $$ select (now() at time zone 'America/Argentina/Buenos_Aires') $$;

create or replace function public.mi_email() returns text
language sql stable as $$ select lower(coalesce(auth.jwt() ->> 'email', '')) $$;

create or replace function public.es_host() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.hosts where email = public.mi_email() and public.mi_email() <> '')
$$;

create or replace function public.mi_cliente_id() returns uuid
language sql stable security definer set search_path = public as $$
  select id from public.clientes where user_id = auth.uid()
$$;

-- Lunes de la semana (semana lunes a domingo).
create or replace function public.semana(d date) returns date
language sql immutable as $$ select d - (extract(isodow from d)::int - 1) $$;

-- Horario: L-V 8-13 y 15-22, sáb 10-20, dom cerrado.
create or replace function public.franjas(d date) returns int4range[]
language sql stable as $$
  select case extract(isodow from d)::int
    when 7 then array[]::int4range[]
    when 6 then array[int4range(600, 1200)]
    else array[int4range(480, 780), int4range(900, 1320)]
  end
$$;

create or replace function public.armar_tramos(p_pasos jsonb, p_inicio int) returns jsonb
language plpgsql immutable as $$
declare t int := p_inicio; p jsonb; out jsonb := '[]'::jsonb;
begin
  for p in select * from jsonb_array_elements(p_pasos) loop
    out := out || jsonb_build_array(jsonb_build_object(
      'k', p->>'k', 'label', p->>'label', 'res', p->'res', 'start', t, 'end', t + (p->>'min')::int));
    t := t + (p->>'min')::int;
  end loop;
  return out;
end $$;

-- ¿Entran estos tramos ese día? Devuelve null si sí, o el motivo si no.
create or replace function public.chequear(p_fecha date, p_tramos jsonb, p_ignorar uuid default null) returns text
language plpgsql stable security definer set search_path = public as $$
declare
  a int; z int; tr jsonb; r text; cap int; carga int; nombre_r text;
begin
  if cardinality(franjas(p_fecha)) = 0
     or exists (select 1 from bloqueos where fecha = p_fecha and dia_entero) then
    return 'cerrado';
  end if;
  a := (p_tramos->0->>'start')::int;
  z := (p_tramos->-1->>'end')::int;
  if not exists (select 1 from unnest(franjas(p_fecha)) f where a >= lower(f) and z <= upper(f)) then
    return 'fuera de horario';
  end if;
  for tr in select * from jsonb_array_elements(p_tramos) loop
    for r in select * from jsonb_array_elements_text(tr->'res') loop
      select cupo, corto into cap, nombre_r from recursos where id = r;
      if cap is null then return 'equipo desconocido'; end if;
      if exists (select 1 from bloqueos b where b.fecha = p_fecha and not b.dia_entero
                 and (b.recurso = 'all' or b.recurso = r)
                 and b.inicio < (tr->>'end')::int and b.fin > (tr->>'start')::int) then
        return nombre_r || ' bloqueado';
      end if;
      -- Ocupación máxima del equipo dentro del tramo.
      with seg as (
        select greatest((x->>'start')::int, (tr->>'start')::int) s, least((x->>'end')::int, (tr->>'end')::int) e
        from turnos t, jsonb_array_elements(t.tramos) x
        where t.fecha = p_fecha and t.estado <> 'cancelado' and t.id is distinct from p_ignorar
          and x->'res' ? r
          and (x->>'start')::int < (tr->>'end')::int and (x->>'end')::int > (tr->>'start')::int
      )
      select coalesce(max((select count(*) from seg s2 where s2.s <= p.s and s2.e > p.s)), 0)
        into carga from seg p;
      if carga + 1 > cap then return nombre_r || ' completo'; end if;
    end loop;
  end loop;
  return null;
end $$;

-- Un solo cambio de agenda por día a la vez, para que dos personas no se pisen el último lugar.
create or replace function public.trabar_dia(d date) returns void
language sql as $$ select pg_advisory_xact_lock(hashtext('simviosis-turnos-' || d::text)) $$;

create or replace function public.minutos_hasta(p_fecha date, p_inicio int) returns numeric
language sql stable as $$
  select extract(epoch from ((p_fecha + make_interval(mins => p_inicio)) - public.ahora_ar())) / 60
$$;

-- =====================================================================
-- Altas de usuarios
-- =====================================================================
-- Al crearse un usuario (Google, Apple o mail) se vincula con su ficha si el host
-- ya lo había dado de alta con ese mail; si no, se crea una ficha "nuevo".
create or replace function public.al_crear_usuario() returns trigger
language plpgsql security definer set search_path = public as $$
declare em text := lower(coalesce(new.email, ''));
begin
  if em = '' then return new; end if;
  update clientes set user_id = new.id where email = em and user_id is null;
  if not found then
    insert into clientes (user_id, email, nombre)
    values (new.id, em, nullif(coalesce(new.raw_user_meta_data->>'full_name', new.raw_user_meta_data->>'name', ''), ''))
    on conflict (email) do nothing;
  end if;
  return new;
end $$;

create trigger al_crear_usuario after insert on auth.users
  for each row execute function public.al_crear_usuario();

-- El primero que lo pida queda como dueño, solo mientras no haya ningún host.
create or replace function public.soy_el_dueno() returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if public.mi_email() = '' then raise exception 'Tenés que iniciar sesión'; end if;
  lock table hosts in exclusive mode;
  if exists (select 1 from hosts) then return false; end if;
  insert into hosts (email, nombre, dueno) values (public.mi_email(), 'Dueño', true);
  return true;
end $$;

create or replace function public.hay_hosts() returns boolean
language sql stable security definer set search_path = public as $$ select exists (select 1 from hosts) $$;

-- ---------- Cliente: sus propios datos ----------
create or replace function public.guardar_mis_datos(p_nombre text, p_nacimiento date, p_celular text,
  p_objetivos text[] default null, p_acepta boolean default null, p_conocio text default null, p_conocio_otro text default null,
  p_sexo text default null, p_promos boolean default null)
returns public.clientes
language plpgsql security definer set search_path = public as $$
declare c clientes;
begin
  if coalesce(trim(p_nombre), '') = '' or p_nacimiento is null or coalesce(trim(p_celular), '') = ''
     or coalesce(cardinality(p_objetivos), 0) = 0 or coalesce(p_conocio, '') = ''
     or (p_conocio = 'otro' and coalesce(trim(p_conocio_otro), '') = '') then
    raise exception 'Completá nombre, fecha de nacimiento, celular, objetivo y cómo nos conociste';
  end if;
  if p_nacimiento > current_date or p_nacimiento < current_date - interval '110 years' then
    raise exception 'Revisá la fecha de nacimiento';
  end if;
  if p_sexo is not null and p_sexo not in ('hombre', 'mujer') then raise exception 'Sexo inválido'; end if;
  update clientes set nombre = trim(p_nombre), fecha_nacimiento = p_nacimiento,
    edad = extract(year from age(current_date, p_nacimiento))::int,
    celular = trim(p_celular), objetivos = p_objetivos, como_nos_conocio = p_conocio,
    sexo = coalesce(p_sexo, sexo),
    acepta_promos = coalesce(p_promos, acepta_promos),
    como_nos_conocio_otro = case when p_conocio = 'otro' then left(trim(p_conocio_otro), 120) end,
    acepto_terminos_at = case when p_acepta then coalesce(acepto_terminos_at, now()) else acepto_terminos_at end
  where user_id = auth.uid() returning * into c;
  if c.id is null then raise exception 'No encontramos tu ficha'; end if;
  return c;
end $$;

-- p_pedido: id de protocolo, 'sueltas' o 'invitado'
create or replace function public.elegir_alta(p_pedido text) returns public.clientes
language plpgsql security definer set search_path = public as $$
declare c clientes;
begin
  if p_pedido <> 'invitado' and p_pedido <> 'sueltas' and not exists (select 1 from protocolos where id = p_pedido) then
    raise exception 'Protocolo inválido';
  end if;
  update clientes set
    estado = case when p_pedido = 'invitado' then 'invitado' else 'pendiente' end,
    pedido = case when p_pedido = 'invitado' then pedido else p_pedido end
  where user_id = auth.uid() and estado in ('nuevo', 'invitado', 'pendiente')
  returning * into c;
  if c.id is null then raise exception 'Tu cuenta ya está activa'; end if;
  return c;
end $$;

-- Apple exige poder borrar la cuenta desde la app.
create or replace function public.borrar_mi_cuenta() returns void
language plpgsql security definer set search_path = public, auth as $$
declare uid uuid := auth.uid();
begin
  if uid is null then raise exception 'Tenés que iniciar sesión'; end if;
  delete from public.clientes where user_id = uid;
  delete from auth.users where id = uid;
end $$;

-- =====================================================================
-- Turnos
-- =====================================================================
-- (reservar y mover_turno: ver más abajo, protocolo personal)

-- (reservar y mover_turno: ver más abajo, protocolo personal)

create or replace function public.cancelar_turno(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_host boolean := es_host(); t turnos;
begin
  select * into t from turnos where id = p_id;
  if t.id is null or (not v_host and t.cliente_id is distinct from mi_cliente_id()) then raise exception 'Turno inexistente'; end if;
  if not v_host and (t.estado <> 'reservado' or minutos_hasta(t.fecha, t.inicio) < 120) then
    raise exception 'Faltan menos de 2 horas: ya no se puede cancelar';
  end if;
  update turnos set estado = 'cancelado' where id = p_id;
  update libres set usado_en = null where usado_en = p_id;
  delete from libres where origen = p_id and usado_en is null;
end $$;

-- Host: asistió / no vino / volver a reservado.
create or replace function public.marcar_turno(p_id uuid, p_estado text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not es_host() then raise exception 'Solo para hosts'; end if;
  if p_estado not in ('reservado', 'asistio', 'ausente') then raise exception 'Estado inválido'; end if;
  update turnos set estado = p_estado where id = p_id and estado <> 'cancelado';
end $$;

create or replace function public.eliminar_turno(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not es_host() then raise exception 'Solo para hosts'; end if;
  update libres set usado_en = null where usado_en = p_id;
  delete from turnos where id = p_id;
end $$;

-- Ocupación de un día sin datos personales: lo que necesita el celular para mostrar horarios libres.
create or replace function public.ocupacion(p_desde date, p_hasta date)
returns table (turno uuid, fecha date, tramos jsonb)
language sql stable security definer set search_path = public as $$
  select id, fecha, tramos from turnos
  where fecha between p_desde and p_hasta and estado <> 'cancelado' and auth.uid() is not null
$$;

-- Host: registrar pago (nueva fecha de vencimiento) y habilitar.
create or replace function public.registrar_pago(p_cliente uuid, p_proximo date) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not es_host() then raise exception 'Solo para hosts'; end if;
  update clientes set proximo_pago = p_proximo where id = p_cliente;
end $$;

-- =====================================================================
-- Permisos (Row Level Security)
-- =====================================================================
alter table public.recursos enable row level security;
alter table public.protocolos enable row level security;
alter table public.ofertas enable row level security;
alter table public.hosts enable row level security;
alter table public.clientes enable row level security;
alter table public.bloqueos enable row level security;
alter table public.turnos enable row level security;
alter table public.libres enable row level security;
alter table public.registros enable row level security;

create policy "catalogo visible" on public.recursos for select using (true);
create policy "catalogo visible" on public.protocolos for select using (true);
create policy "catalogo visible" on public.ofertas for select using (true);

create policy "hosts ven el equipo" on public.hosts for select using (es_host() or email = mi_email());
create policy "hosts suman hosts" on public.hosts for insert with check (es_host() and not dueno);
create policy "hosts quitan hosts" on public.hosts for delete using (es_host() and not dueno);

create policy "cliente ve su ficha" on public.clientes for select using (user_id = auth.uid() or es_host());
create policy "host da altas" on public.clientes for insert with check (es_host());
create policy "host edita clientes" on public.clientes for update using (es_host()) with check (es_host());
create policy "host borra clientes" on public.clientes for delete using (es_host());

create policy "bloqueos visibles" on public.bloqueos for select using (auth.uid() is not null);
create policy "host bloquea" on public.bloqueos for insert with check (es_host());
create policy "host desbloquea" on public.bloqueos for delete using (es_host());

-- Turnos: se leen los propios (o todos si sos host). Se escriben solo con las funciones de arriba.
create policy "ver turnos" on public.turnos for select using (cliente_id = mi_cliente_id() or es_host());
create policy "ver libres" on public.libres for select using (cliente_id = mi_cliente_id() or es_host());

create policy "ver registros" on public.registros for select using (cliente_id = mi_cliente_id() or es_host());
create policy "cargar registro" on public.registros for insert with check (cliente_id = mi_cliente_id());
create policy "borrar registro" on public.registros for delete using (cliente_id = mi_cliente_id());

-- Las funciones internas no se llaman desde afuera.
revoke execute on function public.chequear(date, jsonb, uuid) from public, anon, authenticated;
revoke execute on function public.trabar_dia(date) from public, anon, authenticated;
revoke execute on function public.al_crear_usuario() from public, anon, authenticated;

-- =====================================================================
-- Catálogo inicial (generado desde demo/engine.js)
-- =====================================================================
insert into public.recursos (id, nombre, corto, cupo, color) values
  ('hiper', 'Cámara hiperbárica', 'Hiperbárica', 1, '#00D96C'),
  ('luz', 'Luz roja e infrarroja', 'Luz roja', 2, '#E43A22'),
  ('botas', 'Botas de compresión', 'Botas', 2, '#1756E6'),
  ('sauna', 'Sauna seco', 'Sauna', 3, '#5B25DB'),
  ('crio', 'Crioterapia', 'Crio', 3, '#1E8BFF');
insert into public.protocolos (id, nombre, nombre_largo, orden) values
  ('longevidad', 'Longevidad', 'Membresía Longevidad', 1),
  ('deporte', 'Rendimiento deportivo', 'Membresía Rendimiento deportivo', 2),
  ('estetica', 'Estética', 'Membresía Estética', 3),
  ('restored', 'Restored Athletic', 'Restored Athletic', 4),
  ('tissue', 'Tissue Repair', 'Tissue Repair', 5);
insert into public.ofertas (id, protocolo_id, nombre, bloque, pasos, orden) values
  ('t-hiper', null, 'Cámara hiperbárica', null, '[{"k":"hiper","label":"Cámara hiperbárica","res":["hiper"],"min":70}]'::jsonb, 1),
  ('t-luz', null, 'Luz roja e infrarroja', null, '[{"k":"luz","label":"Luz roja","res":["luz"],"min":24}]'::jsonb, 2),
  ('t-sauna', null, 'Sauna seco', null, '[{"k":"sauna","label":"Sauna seco","res":["sauna"],"min":30}]'::jsonb, 3),
  ('t-botas', null, 'Botas de compresión', null, '[{"k":"botas","label":"Botas de compresión","res":["botas"],"min":20}]'::jsonb, 4),
  ('t-crio', null, 'Crioterapia', null, '[{"k":"crio","label":"Crioterapia","res":["crio"],"min":10}]'::jsonb, 5),
  ('t-contraste', null, 'Terapia de contraste', null, '[{"k":"contraste","label":"Contraste","res":["sauna","crio"],"min":25}]'::jsonb, 6),
  ('lon-1', 'longevidad', 'Longevidad · Día 1', 'Día 1', '[{"k":"luz","label":"Luz roja","res":["luz"],"min":24},{"k":"hiper","label":"Cámara hiperbárica","res":["hiper"],"min":70},{"k":"sauna","label":"Sauna seco","res":["sauna"],"min":20}]'::jsonb, 7),
  ('lon-2', 'longevidad', 'Longevidad · Día 2', 'Día 2', '[{"k":"luz","label":"Luz roja","res":["luz"],"min":24},{"k":"sauna","label":"Sauna seco","res":["sauna"],"min":20}]'::jsonb, 8),
  ('lon-3', 'longevidad', 'Longevidad · Día 3', 'Día 3', '[{"k":"luz","label":"Luz roja","res":["luz"],"min":24},{"k":"hiper","label":"Cámara hiperbárica","res":["hiper"],"min":70},{"k":"crio","label":"Crioterapia","res":["crio"],"min":3}]'::jsonb, 9),
  ('dep-1', 'deporte', 'Rendimiento deportivo · Día 1', 'Día 1', '[{"k":"hiper","label":"Cámara hiperbárica","res":["hiper"],"min":70},{"k":"crio","label":"Crioterapia","res":["crio"],"min":5},{"k":"luz","label":"Luz roja","res":["luz"],"min":24}]'::jsonb, 10),
  ('dep-2', 'deporte', 'Rendimiento deportivo · Día 2', 'Día 2', '[{"k":"contraste","label":"Contraste","res":["sauna","crio"],"min":25},{"k":"botas","label":"Botas de compresión","res":["botas"],"min":30}]'::jsonb, 11),
  ('dep-3', 'deporte', 'Rendimiento deportivo · Día 3', 'Día 3', '[{"k":"luz","label":"Luz roja","res":["luz"],"min":24},{"k":"crio","label":"Crioterapia","res":["crio"],"min":5},{"k":"botas","label":"Botas de compresión","res":["botas"],"min":20}]'::jsonb, 12),
  ('est-1', 'estetica', 'Estética · Día 1', 'Día 1', '[{"k":"luz","label":"Luz roja","res":["luz"],"min":24},{"k":"crio","label":"Crioterapia","res":["crio"],"min":3}]'::jsonb, 13),
  ('est-2', 'estetica', 'Estética · Día 2', 'Día 2', '[{"k":"luz","label":"Luz roja","res":["luz"],"min":24},{"k":"sauna","label":"Sauna seco","res":["sauna"],"min":20},{"k":"botas","label":"Botas de compresión","res":["botas"],"min":20}]'::jsonb, 14),
  ('est-3', 'estetica', 'Estética · Día 3', 'Día 3', '[{"k":"luz","label":"Luz roja","res":["luz"],"min":24},{"k":"crio","label":"Crioterapia","res":["crio"],"min":3},{"k":"botas","label":"Botas de compresión","res":["botas"],"min":20},{"k":"sauna","label":"Sauna seco","res":["sauna"],"min":20}]'::jsonb, 15),
  ('res-1', 'restored', 'Restored Athletic · Sesión', 'Sesión', '[{"k":"hiper","label":"Cámara hiperbárica","res":["hiper"],"min":70},{"k":"crio","label":"Crioterapia","res":["crio"],"min":5},{"k":"luz","label":"Luz roja","res":["luz"],"min":24}]'::jsonb, 16),
  ('tis-1', 'tissue', 'Tissue Repair · Sesión', 'Sesión', '[{"k":"hiper","label":"Cámara hiperbárica","res":["hiper"],"min":90},{"k":"luz","label":"Luz roja","res":["luz"],"min":24}]'::jsonb, 17);
-- Membresías por terapia y protocolo base de deporte (17/12)
insert into public.protocolos (id, nombre, nombre_largo, orden, por_semana) values
  ('deporte-base', 'Protocolo base', 'Protocolo base', 0, 3),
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
  ('dpb-1', 'deporte-base', 'Protocolo base · Día 1', 'Día 1', '[{"k":"sauna","label":"Sauna seco","res":["sauna"],"min":20},{"k":"crio","label":"Crioterapia","res":["crio"],"min":5},{"k":"luz","label":"Luz roja","res":["luz"],"min":24}]'::jsonb, 18),
  ('dpb-2', 'deporte-base', 'Protocolo base · Día 2', 'Día 2', '[{"k":"sauna","label":"Sauna seco","res":["sauna"],"min":20},{"k":"crio","label":"Crioterapia","res":["crio"],"min":5},{"k":"botas","label":"Botas de compresión","res":["botas"],"min":20}]'::jsonb, 19),
  ('dpb-3', 'deporte-base', 'Protocolo base · Día 3', 'Día 3', '[{"k":"luz","label":"Luz roja","res":["luz"],"min":24},{"k":"sauna","label":"Sauna seco","res":["sauna"],"min":20},{"k":"botas","label":"Botas de compresión","res":["botas"],"min":20}]'::jsonb, 20),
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

-- Cuántos días (bloques) tiene el protocolo al que pertenece una oferta del plan.
create or replace function public.bloques_protocolo(p_cliente uuid, p_oferta text) returns int
language sql stable security definer set search_path = public as $$
  select case when p_oferta ~ '^mio-[0-9]+$'
    then (select coalesce(jsonb_array_length(bloques), 0) from clientes where id = p_cliente)
    else (select count(*)::int from ofertas where protocolo_id is not null
          and protocolo_id = (select protocolo_id from ofertas where id = p_oferta)) end
$$;
revoke execute on function public.bloques_protocolo(uuid, text) from public, anon;

-- Sergio 19/12: por cliente, el host puede permitir acumular: un total de sesiones del plan por
-- período de 30 días (alineado con su vencimiento) en vez del máximo semanal. Sigue 1 por día.
alter table public.clientes add column if not exists acumula int check (acumula between 1 and 62);
create or replace function public.periodo_inicio(p_vence date, p_fecha date) returns date
language sql stable as $$
  select case when p_vence is null then date_trunc('month', p_fecha)::date
              else p_vence + 30 * floor((p_fecha - p_vence)::numeric / 30)::int end
$$;

-- Sergio 19/12: clientes sin cargo (dueño, canje, empleado u otro): no pagan y no cuentan en Números; la membresía vence igual.
alter table public.clientes add column if not exists sin_cargo text check (sin_cargo in ('dueno', 'canje', 'empleado', 'otro'));
create or replace function public.reservar(
  p_oferta text, p_fecha date, p_inicio int,
  p_cliente uuid default null, p_omitir int[] default '{}', p_libre uuid default null
) returns public.turnos
language plpgsql security definer set search_path = public as $$
declare
  v_host boolean := es_host();
  cid uuid := coalesce(case when v_host then p_cliente end, mi_cliente_id());
  c clientes; o ofertas; l libres; v_ks text[];
  v_src jsonb; v_bloque text;
  v_pasos jsonb; v_omitidos jsonb := '[]'::jsonb; v_tramos jsonb; v_plan boolean; v_motivo text; t turnos; v_nombre text; v_max int; v_pi date;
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
    v_nombre := (l.paso->>'label') || ' · libre de tu día';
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
    elsif p_oferta ~ '^combo:[a-z]+(,[a-z]+)+$' then
      -- Varias terapias sueltas juntas, en el orden elegido (Sergio 18/12).
      v_ks := string_to_array(substring(p_oferta from 7), ',');
      if cardinality(v_ks) > 6 or (select count(distinct k) from unnest(v_ks) k) <> cardinality(v_ks)
         or (select count(*) from unnest(v_ks) k join ofertas o2 on o2.id = 't-' || k and o2.protocolo_id is null) <> cardinality(v_ks) then
        raise exception 'Combinación de terapias inválida';
      end if;
      select jsonb_agg(e.x order by u.i, e.j) into v_src
        from unnest(v_ks) with ordinality u(k, i) join ofertas o2 on o2.id = 't-' || u.k
        cross join lateral jsonb_array_elements(o2.pasos) with ordinality e(x, j);
      select string_agg(o2.nombre, ' + ' order by u.i) into v_nombre
        from unnest(v_ks) with ordinality u(k, i) join ofertas o2 on o2.id = 't-' || u.k;
      v_plan := false;
    else
      select * into o from ofertas where id = p_oferta;
      if o.id is null then raise exception 'Terapia inexistente'; end if;
      v_plan := o.protocolo_id is not null;
      if v_plan and o.protocolo_id is distinct from c.protocolo then raise exception 'Ese día no es de tu protocolo'; end if;
      v_src := o.pasos; v_bloque := o.bloque;
    end if;
    select coalesce(jsonb_agg(x order by i), '[]'::jsonb) into v_pasos
      from jsonb_array_elements(v_src) with ordinality e(x, i) where not ((i - 1)::int = any(p_omitir));
    select coalesce(jsonb_agg(x order by i), '[]'::jsonb) into v_omitidos
      from jsonb_array_elements(v_src) with ordinality e(x, i) where (i - 1)::int = any(p_omitir);
    if jsonb_array_length(v_pasos) = 0 then raise exception 'Elegí al menos una terapia'; end if;
    if jsonb_array_length(v_omitidos) > 0 and not v_plan then raise exception 'Solo se pueden destildar terapias de un día del protocolo'; end if;
    v_nombre := case when v_plan then (select p.nombre from protocolos p where id = c.protocolo) || ' · ' || v_bloque else coalesce(o.nombre, v_nombre) end;
  end if;

  perform trabar_dia(p_fecha);
  v_max := coalesce(c.por_semana, (select por_semana from protocolos where id = c.protocolo), 3);
  if v_plan and c.acumula is not null then
    -- Sergio 19/12: cliente que puede acumular: tope por período de 30 días en vez de por semana.
    v_pi := periodo_inicio(c.proximo_pago, p_fecha);
    if (select count(*) from turnos where cliente_id = cid and del_plan and estado <> 'cancelado'
        and fecha >= v_pi and fecha < v_pi + 30) >= c.acumula then
      raise exception 'Ya usaste las % sesiones de ese mes', c.acumula;
    end if;
  elsif v_plan and (select count(*) from turnos where cliente_id = cid and del_plan and estado <> 'cancelado'
               and semana(fecha) = semana(p_fecha)) >= v_max then
    raise exception 'Ya usaste las % sesiones de esa semana', v_max;
  end if;
  -- Sergio 19/12: cada día del protocolo una vez por semana y como máximo una sesión del protocolo por día.
  if v_plan and exists (select 1 from turnos where cliente_id = cid and del_plan and estado <> 'cancelado' and fecha = p_fecha) then
    raise exception 'Ya tenés una sesión de tu protocolo ese día';
  end if;
  -- La regla del día repetido aplica si el protocolo tiene al menos tantos días como sesiones por semana
  -- (las membresías de una sola terapia tienen un único bloque que se repite).
  if v_plan and c.acumula is null and bloques_protocolo(cid, p_oferta) >= v_max and exists (select 1 from turnos where cliente_id = cid and del_plan and estado <> 'cancelado'
                        and oferta_id = p_oferta and semana(fecha) = semana(p_fecha)) then
    raise exception '% ya está reservado esa semana', v_bloque;
  end if;
  v_tramos := armar_tramos(v_pasos, p_inicio);
  -- Sergio 19/12: una persona no puede tener dos sesiones superpuestas.
  if exists (select 1 from turnos where cliente_id = cid and fecha = p_fecha and estado <> 'cancelado'
             and inicio < (v_tramos->-1->>'end')::int and fin > p_inicio) then
    raise exception 'Ya tenés otra sesión en ese horario';
  end if;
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
declare v_host boolean := es_host(); t turnos; v_tramos jsonb; v_motivo text; v_max int; c clientes; v_pi date;
begin
  select * into t from turnos where id = p_id;
  if t.id is null or (not v_host and t.cliente_id is distinct from mi_cliente_id()) then raise exception 'Sesión inexistente'; end if;
  if t.estado <> 'reservado' and not v_host then raise exception 'Esa sesión ya no se puede cambiar'; end if;
  if not v_host and minutos_hasta(t.fecha, t.inicio) < 120 then
    raise exception 'Faltan menos de 2 horas: ya no se puede cambiar';
  end if;
  if not v_host and minutos_hasta(p_fecha, p_inicio) < 0 then raise exception 'Ese horario ya pasó'; end if;
  select * into c from clientes where id = t.cliente_id;
  v_max := coalesce(c.por_semana, (select por_semana from protocolos where id = c.protocolo), 3);
  if t.del_plan and c.acumula is not null then
    v_pi := periodo_inicio(c.proximo_pago, p_fecha);
    if (select count(*) from turnos where cliente_id = t.cliente_id and id <> t.id and del_plan and estado <> 'cancelado'
        and fecha >= v_pi and fecha < v_pi + 30) >= c.acumula then
      raise exception 'Ya hay % sesiones en ese mes', c.acumula;
    end if;
  elsif t.del_plan and semana(p_fecha) <> semana(t.fecha) and (select count(*) from turnos where cliente_id = t.cliente_id
      and del_plan and estado <> 'cancelado' and semana(fecha) = semana(p_fecha)) >= v_max then
    raise exception 'Ya hay % sesiones en esa semana', v_max;
  end if;
  if t.del_plan and exists (select 1 from turnos where cliente_id = t.cliente_id and id <> t.id and del_plan
      and estado <> 'cancelado' and fecha = p_fecha) then
    raise exception 'Ya hay una sesión del protocolo ese día';
  end if;
  if t.del_plan and c.acumula is null and bloques_protocolo(t.cliente_id, t.oferta_id) >= v_max and exists (select 1 from turnos where cliente_id = t.cliente_id and id <> t.id and del_plan
      and estado <> 'cancelado' and oferta_id = t.oferta_id and semana(fecha) = semana(p_fecha)) then
    raise exception 'Ese día del protocolo ya está reservado esa semana';
  end if;
  perform trabar_dia(least(p_fecha, t.fecha));
  perform trabar_dia(greatest(p_fecha, t.fecha));
  v_tramos := armar_tramos(t.pasos, p_inicio);
  if exists (select 1 from turnos where cliente_id = t.cliente_id and id <> t.id and fecha = p_fecha and estado <> 'cancelado'
             and inicio < (v_tramos->-1->>'end')::int and fin > p_inicio) then
    raise exception 'Ya hay otra sesión suya en ese horario';
  end if;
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

-- Membresía Bienestar
insert into public.protocolos (id, nombre, nombre_largo, orden, por_semana) values ('bienestar', 'Bienestar', 'Membresía Bienestar', 6, 3) on conflict (id) do nothing;
insert into public.ofertas (id, protocolo_id, nombre, bloque, pasos, orden) values
  ('bie-1', 'bienestar', 'Bienestar · Día 1', 'Día 1', '[{"k":"luz","label":"Luz roja","res":["luz"],"min":24},{"k":"hiper","label":"Cámara hiperbárica","res":["hiper"],"min":70},{"k":"sauna","label":"Sauna seco","res":["sauna"],"min":20}]'::jsonb, 40),
  ('bie-2', 'bienestar', 'Bienestar · Día 2', 'Día 2', '[{"k":"luz","label":"Luz roja","res":["luz"],"min":24},{"k":"sauna","label":"Sauna seco","res":["sauna"],"min":20}]'::jsonb, 41),
  ('bie-3', 'bienestar', 'Bienestar · Día 3', 'Día 3', '[{"k":"luz","label":"Luz roja","res":["luz"],"min":24},{"k":"sauna","label":"Sauna seco","res":["sauna"],"min":20},{"k":"crio","label":"Crioterapia","res":["crio"],"min":3}]'::jsonb, 42)
on conflict (id) do nothing;
update public.protocolos set extras = normalizar_pasos('[{"k":"sauna","min":20}]'::jsonb, 10) where id = 'bienestar';

-- Avisos en el celular (Web Push), pg_cron y Vault: ver supabase/migrations/20261217d_protocolo_base_y_avisos.sql
-- (no van acá porque las pruebas locales corren sin pg_cron ni Vault).

-- Pass day (Sergio 18/12).
insert into public.ofertas (id, protocolo_id, nombre, bloque, pasos, orden) values
  ('pd-cam', null, 'Pass day con cámara', null, '[{"k":"hiper","label":"Cámara hiperbárica","res":["hiper"],"min":70},{"k":"luz","label":"Luz roja","res":["luz"],"min":24},{"k":"botas","label":"Botas de compresión","res":["botas"],"min":20},{"k":"sauna","label":"Sauna seco","res":["sauna"],"min":20},{"k":"crio","label":"Crioterapia","res":["crio"],"min":5}]'::jsonb, 40),
  ('pd-cam-c', null, 'Pass day con cámara · final contraste', null, '[{"k":"hiper","label":"Cámara hiperbárica","res":["hiper"],"min":70},{"k":"luz","label":"Luz roja","res":["luz"],"min":24},{"k":"botas","label":"Botas de compresión","res":["botas"],"min":20},{"k":"contraste","label":"Contraste","res":["sauna","crio"],"min":25}]'::jsonb, 41),
  ('pd', null, 'Pass day sin cámara', null, '[{"k":"luz","label":"Luz roja","res":["luz"],"min":24},{"k":"botas","label":"Botas de compresión","res":["botas"],"min":20},{"k":"sauna","label":"Sauna seco","res":["sauna"],"min":20},{"k":"crio","label":"Crioterapia","res":["crio"],"min":5}]'::jsonb, 42),
  ('pd-c', null, 'Pass day sin cámara · final contraste', null, '[{"k":"luz","label":"Luz roja","res":["luz"],"min":24},{"k":"botas","label":"Botas de compresión","res":["botas"],"min":20},{"k":"contraste","label":"Contraste","res":["sauna","crio"],"min":25}]'::jsonb, 43)
on conflict (id) do update set nombre = excluded.nombre, pasos = excluded.pasos, orden = excluded.orden;

-- Aviso al host de cada reserva: ver supabase/migrations/20261218e_passday_combos_aviso_host.sql (usa pg_net y Vault).

-- ---------- Protocolos editables y cámara de 90 (18/12) ----------
insert into public.ofertas (id, protocolo_id, nombre, bloque, pasos, orden) values
  ('t-hiperlarga', null, 'Cámara hiperbárica 90 min', null, '[{"k":"hiper","label":"Cámara hiperbárica","res":["hiper"],"min":90}]', 7)
on conflict (id) do update set nombre = excluded.nombre, pasos = excluded.pasos;

-- 2) El host edita los protocolos estándar (días, terapias, minutos, veces por semana y libres).
create or replace function public.guardar_protocolo(p_id text, p_bloques jsonb, p_por_semana int, p_extras jsonb default '[]'::jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare v jsonb; p protocolos; pref text; base int; i int := 0; blk jsonb;
begin
  if not es_host() then raise exception 'Solo para hosts'; end if;
  select * into p from protocolos where id = p_id;
  if p.id is null then raise exception 'Protocolo inexistente'; end if;
  if p_por_semana is null or p_por_semana not between 1 and 7 then raise exception 'Veces por semana: entre 1 y 7'; end if;
  v := normalizar_bloques(p_bloques);
  if v is null then raise exception 'Falta la distribución'; end if;
  select regexp_replace(min(id), '-[0-9]+$|-s$', ''), min(orden) into pref, base from ofertas where protocolo_id = p_id;
  pref := coalesce(pref, p_id); base := coalesce(base, 100);
  update protocolos set por_semana = p_por_semana, extras = coalesce(normalizar_pasos(p_extras, 10), '[]'::jsonb) where id = p_id;
  -- Los turnos guardan sus propios pasos: reemplazar los bloques no toca lo ya reservado.
  delete from ofertas where protocolo_id = p_id;
  for blk in select * from jsonb_array_elements(v) loop
    i := i + 1;
    insert into ofertas (id, protocolo_id, nombre, bloque, pasos, orden)
    values (case when jsonb_array_length(v) = 1 and p_id like 'm-%' then pref || '-s' else pref || '-' || i end,
            p_id, p.nombre || ' · ' || (blk->>'name'), blk->>'name', blk->'steps', base + i - 1);
  end loop;
end $$;
revoke execute on function public.guardar_protocolo(text, jsonb, int, jsonb) from public, anon;
grant execute on function public.guardar_protocolo(text, jsonb, int, jsonb) to authenticated;
-- Precios y cobros: solo los ve el host (Sergio 18/12). Los clientes no ven precios.
create table if not exists public.precios (
  id text primary key,            -- id del protocolo/membresía (longevidad, m-sauna-3) o de la oferta suelta (t-hiper, pd-cam)
  monto integer check (monto >= 0),
  promo integer check (promo >= 0), -- precio del primer mes, si hay promoción
  actualizado_at timestamptz not null default now()
);
create table if not exists public.pagos (
  id uuid primary key default gen_random_uuid(),
  cliente_id uuid references public.clientes(id) on delete set null, -- si el cliente borra su cuenta, el cobro queda para los números
  fecha date not null default (now() at time zone 'America/Argentina/Buenos_Aires')::date,
  protocolo text,
  monto integer not null check (monto >= 0),
  created_at timestamptz not null default now()
);
create index if not exists pagos_fecha on public.pagos (fecha);
alter table public.precios enable row level security;
alter table public.pagos enable row level security;
create policy "host ve precios" on public.precios for select using (es_host());
create policy "host carga precios" on public.precios for insert with check (es_host());
create policy "host cambia precios" on public.precios for update using (es_host()) with check (es_host());
create policy "host borra precios" on public.precios for delete using (es_host());
create policy "host ve pagos" on public.pagos for select using (es_host());
create policy "host registra pagos" on public.pagos for insert with check (es_host());
create policy "host corrige pagos" on public.pagos for delete using (es_host());
create policy "host edita pagos" on public.pagos for update using (es_host()) with check (es_host());
alter table public.pagos add column if not exists medio text check (medio in ('transferencia', 'mercadopago', 'debito', 'credito', 'efectivo'));

-- Precios de la web (dic 2026). monto = precio normal; promo = primer mes.
insert into public.precios (id, monto, promo) values
  ('bienestar', 320000, 290000), ('longevidad', 540000, 500000), ('deporte', 290000, 270000), ('deporte-base', 140000, 110000),
  ('estetica', 160000, null), ('restored', 250000, null), ('tissue', 720000, null),
  ('m-hiper-1', 220000, null), ('m-hiper-2', 400000, null), ('m-hiper-3', 540000, null),
  ('m-luz-3', 110000, 90000), ('m-luz-5', 140000, 120000), ('m-crio-3', 110000, 90000), ('m-crio-5', 140000, 120000),
  ('m-botas-3', 110000, 90000), ('m-botas-5', 140000, 120000), ('m-sauna-3', 110000, 90000), ('m-sauna-5', 140000, null),
  ('m-contraste-3', 140000, 110000), ('m-contraste-5', null, null),
  ('t-hiper', 85000, null), ('t-hiperlarga', 100000, null), ('t-luz', 40000, null), ('t-sauna', 40000, null), ('t-botas', 40000, null),
  ('t-crio', 40000, null), ('t-contraste', 40000, null), ('pd-cam', null, null), ('pd-cam-c', null, null), ('pd', null, null), ('pd-c', null, null)
on conflict (id) do nothing;
-- Precios de Sergio 18/12: pass day $80.000 / con cámara $160.000; toallón $3.500 por día y $40.000 por mes.
insert into public.precios (id, monto) values ('pd', 80000), ('pd-c', 80000), ('pd-cam', 160000), ('pd-cam-c', 160000), ('toallon-dia', 3500), ('toallon-mes', 40000)
on conflict (id) do update set monto = excluded.monto, actualizado_at = now();
-- El toallón sí lo ven los clientes ("Antes de venir", Sergio 18/12); los precios de terapias siguen siendo solo del host.
create policy "clientes ven el toallon" on public.precios for select using (auth.uid() is not null and id like 'toallon-%');
-- Textos que el host edita y ven los clientes (Sergio 18/12): "Antes de venir" (reglas e higiene).
-- Formato simple: una línea que empieza con "# " es un título; cada otra línea es un punto de la lista.
create table if not exists public.textos (
  id text primary key,
  contenido text not null,
  actualizado_at timestamptz not null default now()
);
alter table public.textos enable row level security;
create policy "textos visibles" on public.textos for select using (auth.uid() is not null);
create policy "host carga textos" on public.textos for insert with check (es_host());
create policy "host edita textos" on public.textos for update using (es_host()) with check (es_host());
insert into public.textos (id, contenido) values ('antes_de_venir', $t$Guatemala 5779, Palermo. Se ingresa únicamente con sesión reservada.

# Higiene
Las terapias se hacen sin maquillaje ni cremas corporales: en algunas por higiene y en otras por la efectividad de la terapia y el cuidado del cuerpo.
Podés ducharte en el lugar (la ducha está incluida en todos los servicios) o traer productos desmaquillantes.

# Qué traer
Traje de baño, bikini o conjunto deportivo.
Un par de ojotas.

# Servicio de toallón
Las sesiones sueltas y el pass day incluyen toalla o bata.
Las membresías y protocolos no la incluyen: podés traer la tuya o sumar el toallón.
Toallón por día: $3.500.
Toallón por mes: $40.000 (se abona por mes e incluye todas tus sesiones).

# Cámara hiperbárica
Podés entrar vestido, sin calzado y sin objetos punzantes: collares, anillos, relojes, hebillas.
Podés entrar con el celular, otros dispositivos o un libro.

# Importante
La primera vez firmás un consentimiento con declaración jurada de que tenés apto médico o electrocardiograma con indicación médica cardiovascular.
Cada terapia tiene un tiempo definido para que haga efecto. En los protocolos no se hacen todas las terapias el mismo día: el estímulo se distribuye en la semana.
Nuestro equipo configura y maneja los equipos. Cuando te familiarices con las terapias, decidís si lo configurás vos o si te seguimos asistiendo.$t$)
on conflict (id) do nothing;
-- Contraste con ciclos (Sergio 19/12): opcional { sauna, crio, n }; el total pasa a ser n × (sauna + crio).
create or replace function public.normalizar_paso(st jsonb) returns jsonb
language plpgsql immutable as $$
declare m int := (st->>'min')::int; k text := st->>'k'; c jsonb := st->'ciclo'; cs int; cc int; cn int;
begin
  if k = 'contraste' and c is not null and jsonb_typeof(c) = 'object' then
    cs := (c->>'sauna')::int; cc := (c->>'crio')::int; cn := (c->>'n')::int;
    if cs is null or cs not between 1 and 30 or cc is null or cc not between 1 and 15 or cn is null or cn not between 1 and 10 then
      raise exception 'Ciclos de contraste inválidos';
    end if;
    m := cn * (cs + cc);
  end if;
  if m is null or m not between 1 and 180 then raise exception 'Minutos inválidos'; end if;
  return case k
    when 'hiper' then jsonb_build_object('k', k, 'label', 'Cámara hiperbárica', 'res', '["hiper"]'::jsonb, 'min', m)
    when 'luz' then jsonb_build_object('k', k, 'label', 'Luz roja', 'res', '["luz"]'::jsonb, 'min', m)
    when 'botas' then jsonb_build_object('k', k, 'label', 'Botas de compresión', 'res', '["botas"]'::jsonb, 'min', m)
    when 'sauna' then jsonb_build_object('k', k, 'label', 'Sauna seco', 'res', '["sauna"]'::jsonb, 'min', m)
    when 'crio' then jsonb_build_object('k', k, 'label', 'Crioterapia', 'res', '["crio"]'::jsonb, 'min', m)
    when 'contraste' then jsonb_build_object('k', k, 'label', 'Contraste', 'res', '["sauna","crio"]'::jsonb, 'min', m)
      || case when cn is not null then jsonb_build_object('ciclo', jsonb_build_object('sauna', cs, 'crio', cc, 'n', cn)) else '{}'::jsonb end
  end;
end $$;
-- Sergio 19/12: el host puede eliminar del todo a un cliente dado de baja (por ejemplo cuentas de prueba).
-- Solo si ya está dado de baja. Borra ficha, turnos, registros, libres, espera, avisos y sus pagos.
-- Si la cuenta de acceso no es de un host, también la borra (así el mail queda libre).
create or replace function public.borrar_cliente(p_id uuid) returns void
language plpgsql security definer set search_path = public, auth as $$
declare c clientes; em text;
begin
  if not es_host() then raise exception 'Solo para hosts'; end if;
  select * into c from clientes where id = p_id;
  if c.id is null then raise exception 'No encontramos la ficha'; end if;
  if c.estado <> 'baja' then raise exception 'Primero dalo de baja'; end if;
  delete from pagos where cliente_id = c.id;
  delete from clientes where id = c.id;
  if c.user_id is not null then
    select lower(email) into em from auth.users where id = c.user_id;
    if em is not null and not exists (select 1 from hosts where email = em) then
      delete from auth.users where id = c.user_id;
    end if;
  end if;
end $$;
revoke execute on function public.borrar_cliente(uuid) from public, anon;
grant execute on function public.borrar_cliente(uuid) to authenticated;

-- ---------- Aperturas extra (20261219e) ----------
-- Sergio 19/12: el host puede abrir horarios que normalmente están cerrados (domingos, el corte de 13 a 15).
-- Una apertura suma un tramo a ese día; los tramos que se tocan se unen (8-13 + 13-15 + 15-22 = 8-22).
create table if not exists public.aperturas (
  id uuid primary key default gen_random_uuid(),
  fecha date not null,
  inicio int not null check (inicio >= 360),
  fin int not null check (fin <= 1440 and fin > inicio),
  motivo text,
  created_at timestamptz not null default now()
);
create index if not exists aperturas_fecha on public.aperturas (fecha);
alter table public.aperturas enable row level security;
drop policy if exists "aperturas visibles" on public.aperturas;
create policy "aperturas visibles" on public.aperturas for select using (auth.uid() is not null);
drop policy if exists "host abre" on public.aperturas;
create policy "host abre" on public.aperturas for insert with check (es_host());
drop policy if exists "host cierra apertura" on public.aperturas;
create policy "host cierra apertura" on public.aperturas for delete using (es_host());

-- Horario base (L-V 8-13 y 15-22, sáb 10-20, dom cerrado) + aperturas del host ese día.
create or replace function public.franjas(d date) returns int4range[]
language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(r order by r), array[]::int4range[]) from unnest((
    select range_agg(x) from (
      select unnest(case extract(isodow from d)::int
        when 7 then array[]::int4range[]
        when 6 then array[int4range(600, 1200)]
        else array[int4range(480, 780), int4range(900, 1320)] end) x
      union all
      select int4range(inicio, fin) from aperturas where fecha = d) u)) r
$$;
-- Sergio 19/12: al reservar una suelta o pass day el cliente dice el motivo (dolor, post cirugía, competición...).
alter table public.turnos add column if not exists motivo text check (motivo is null or char_length(motivo) between 1 and 60);

create or replace function public.poner_motivo(p_id uuid, p_motivo text) returns void
language plpgsql security definer set search_path = public as $$
declare t turnos;
begin
  select * into t from turnos where id = p_id;
  if t.id is null or (not es_host() and t.cliente_id is distinct from mi_cliente_id()) then raise exception 'Sesión inexistente'; end if;
  if t.del_plan then raise exception 'El motivo es para sesiones sueltas y pass day'; end if;
  update turnos set motivo = nullif(left(trim(p_motivo), 60), '') where id = p_id;
end $$;
revoke execute on function public.poner_motivo(uuid, text) from public, anon;
grant execute on function public.poner_motivo(uuid, text) to authenticated;

-- Sergio 19/12: los clientes ven el precio de sueltas y pass day (además del toallón). Protocolos y membresías siguen solo para el host.
drop policy if exists "clientes ven el toallon" on public.precios;
drop policy if exists "clientes ven precios publicos" on public.precios;
create policy "clientes ven precios publicos" on public.precios for select using (auth.uid() is not null and id ~ '^(toallon-|t-|pd($|-))');

-- Sergio 19/12: el cliente completa sus datos una vez; después solo los cambia un host.
create or replace function public.guardar_mis_datos(p_nombre text, p_nacimiento date, p_celular text,
  p_objetivos text[] default null, p_acepta boolean default null, p_conocio text default null, p_conocio_otro text default null,
  p_sexo text default null, p_promos boolean default null)
returns public.clientes
language plpgsql security definer set search_path = public as $$
declare c clientes;
begin
  if coalesce(trim(p_nombre), '') = '' or p_nacimiento is null or coalesce(trim(p_celular), '') = ''
     or coalesce(cardinality(p_objetivos), 0) = 0 or coalesce(p_conocio, '') = ''
     or (p_conocio = 'otro' and coalesce(trim(p_conocio_otro), '') = '') then
    raise exception 'Completá nombre, fecha de nacimiento, celular, objetivo y cómo nos conociste';
  end if;
  if p_nacimiento > current_date or p_nacimiento < current_date - interval '110 years' then
    raise exception 'Revisá la fecha de nacimiento';
  end if;
  if p_sexo is not null and p_sexo not in ('hombre', 'mujer') then raise exception 'Sexo inválido'; end if;
  -- Sergio 19/12: una vez completos, los datos los cambia un host desde la ficha.
  if exists (select 1 from clientes where user_id = auth.uid() and acepto_terminos_at is not null and fecha_nacimiento is not null
             and coalesce(celular, '') <> '' and coalesce(cardinality(objetivos), 0) > 0 and como_nos_conocio is not null and sexo is not null) then
    raise exception 'Tus datos ya están cargados: si algo cambió, avisale al equipo de Simviosis';
  end if;
  update clientes set nombre = trim(p_nombre), fecha_nacimiento = p_nacimiento,
    edad = extract(year from age(current_date, p_nacimiento))::int,
    celular = trim(p_celular), objetivos = p_objetivos, como_nos_conocio = p_conocio,
    sexo = coalesce(p_sexo, sexo),
    acepta_promos = coalesce(p_promos, acepta_promos),
    como_nos_conocio_otro = case when p_conocio = 'otro' then left(trim(p_conocio_otro), 120) end,
    acepto_terminos_at = case when p_acepta then coalesce(acepto_terminos_at, now()) else acepto_terminos_at end
  where user_id = auth.uid() returning * into c;
  if c.id is null then raise exception 'No encontramos tu ficha'; end if;
  return c;
end $$;
-- Sergio 19/12: encuesta opcional después de cada sesión (beneficios percibidos). El cliente responde
-- las suyas; el host las ve todas para "Mayores beneficios percibidos" en Números.
create table if not exists public.encuestas (
  id uuid primary key default gen_random_uuid(),
  turno_id uuid not null unique references public.turnos(id) on delete cascade,
  cliente_id uuid references public.clientes(id) on delete cascade,
  beneficios text[] not null default '{}' check (beneficios <@ array['energia', 'fatiga', 'relajado', 'claridad', 'dolor', 'sueno', 'rendimiento', 'nada']::text[]),
  created_at timestamptz not null default now()
);
alter table public.encuestas enable row level security;
drop policy if exists "ver encuestas" on public.encuestas;
create policy "ver encuestas" on public.encuestas for select using (cliente_id = mi_cliente_id() or es_host());
drop policy if exists "cliente responde encuesta" on public.encuestas;
create policy "cliente responde encuesta" on public.encuestas for insert with check (
  cliente_id = mi_cliente_id() and exists (select 1 from turnos t where t.id = turno_id and t.cliente_id = mi_cliente_id() and t.estado <> 'cancelado'));
drop policy if exists "cliente cambia encuesta" on public.encuestas;
create policy "cliente cambia encuesta" on public.encuestas for update using (cliente_id = mi_cliente_id()) with check (cliente_id = mi_cliente_id());
drop policy if exists "host borra encuestas" on public.encuestas;
create policy "host borra encuestas" on public.encuestas for delete using (es_host());
-- Sergio 20/12: diario estilo Daylio. Cada cliente anota cómo se sintió cada día (ánimo 1 a 5, actividades y una nota).
-- Es privado: solo lo ve el propio cliente. El host ve únicamente totales, con resumen_diario().
create table if not exists public.diario (
  id uuid primary key default gen_random_uuid(),
  cliente_id uuid not null references public.clientes(id) on delete cascade,
  fecha date not null,
  animo int not null check (animo between 1 and 5),
  actividades text[] not null default '{}' check (actividades <@ array['entrene', 'dormi', 'sano', 'trabajo', 'estres', 'medite', 'social', 'naturaleza', 'alcohol', 'pantallas', 'dolor', 'descanso']::text[]),
  nota text check (char_length(nota) <= 500),
  created_at timestamptz not null default now(),
  unique (cliente_id, fecha)
);
alter table public.diario enable row level security;
drop policy if exists "diario propio" on public.diario;
create policy "diario propio" on public.diario for all using (cliente_id = mi_cliente_id()) with check (cliente_id = mi_cliente_id() and fecha <= ahora_ar()::date);

create or replace function public.resumen_diario(p_desde date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r jsonb;
begin
  if not es_host() then raise exception 'Solo hosts'; end if;
  with d as (
    select di.*, exists (select 1 from turnos t where t.cliente_id = di.cliente_id and t.fecha = di.fecha
                         and (t.estado = 'asistio' or (t.estado = 'reservado' and t.fecha < ahora_ar()::date))) as con_sesion
    from diario di join clientes c on c.id = di.cliente_id where di.fecha >= p_desde and c.sin_cargo is null)
  select jsonb_build_object(
    'registros', (select count(*) from d),
    'personas', (select count(distinct cliente_id) from d),
    'animo', (select round(avg(animo), 2) from d),
    'con_sesion', (select round(avg(animo), 2) from d where con_sesion),
    'n_con', (select count(*) from d where con_sesion),
    'sin_sesion', (select round(avg(animo), 2) from d where not con_sesion),
    'n_sin', (select count(*) from d where not con_sesion),
    'por_animo', (select coalesce(jsonb_object_agg(animo, n), '{}'::jsonb) from (select animo, count(*) n from d group by animo) x),
    'actividades', (select coalesce(jsonb_object_agg(a, jsonb_build_object('n', n, 'animo', prom)), '{}'::jsonb)
                    from (select a, count(*) n, round(avg(animo), 2) prom from d, unnest(actividades) a group by a) y)
  ) into r;
  return r;
end $$;
revoke execute on function public.resumen_diario(date) from public, anon;
grant execute on function public.resumen_diario(date) to authenticated;

-- Sergio 20/12: en el diario, además de la carita, el cliente puede grabar un audio del día.
-- El audio es privado: solo lo escucha el propio cliente (carpeta <cliente_id>/ del bucket 'diario').
-- transcripcion queda lista para cuando se conecte la IA que saca conclusiones.
alter table public.diario add column if not exists audio text;
alter table public.diario add column if not exists transcripcion text;

-- Sergio 20/12: recordatorio diario opcional para anotar en el diario (21 hs, solo si ese día no anotó).
alter table public.clientes add column if not exists recordar_diario boolean not null default false;
create or replace function public.recordar_diario(p_on boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  if mi_cliente_id() is null then raise exception 'Primero completá tus datos'; end if;
  update clientes set recordar_diario = coalesce(p_on, false) where id = mi_cliente_id();
end $$;
revoke execute on function public.recordar_diario(boolean) from public, anon;
grant execute on function public.recordar_diario(boolean) to authenticated;

-- Sergio 20/12: "¿Qué buscás?" con opciones concretas (por detrás cada una va a una categoría),
-- pregunta de entrenamiento al registrarse, y sueño/energía opcionales en el diario.
do $$ declare n text; begin
  for n in select conname from pg_constraint where conrelid = 'public.clientes'::regclass and contype = 'c' and pg_get_constraintdef(oid) like '%objetivos%' loop
    execute format('alter table public.clientes drop constraint %I', n);
  end loop;
end $$;
alter table public.clientes add constraint clientes_objetivos_check check (objetivos <@ array['bienestar', 'longevidad', 'estetica', 'deporte', 'dolores', 'cirugia', 'competicion', 'dormir', 'estres', 'recuperar', 'rendir', 'energia']::text[]);
alter table public.clientes add column if not exists entrena text check (entrena in ('no', '1-2', '3-4', '5+'));
alter table public.diario add column if not exists sueno numeric(3,1) check (sueno between 0 and 14);
alter table public.diario add column if not exists energia int check (energia between 1 and 5);
drop function if exists public.guardar_mis_datos(text, date, text, text[], boolean, text, text, text, boolean);
create or replace function public.guardar_mis_datos(p_nombre text, p_nacimiento date, p_celular text,
  p_objetivos text[] default null, p_acepta boolean default null, p_conocio text default null, p_conocio_otro text default null,
  p_sexo text default null, p_promos boolean default null, p_entrena text default null)
returns public.clientes
language plpgsql security definer set search_path = public as $$
declare c clientes;
begin
  if coalesce(trim(p_nombre), '') = '' or p_nacimiento is null or coalesce(trim(p_celular), '') = ''
     or coalesce(cardinality(p_objetivos), 0) = 0 or coalesce(p_conocio, '') = ''
     or (p_conocio = 'otro' and coalesce(trim(p_conocio_otro), '') = '') then
    raise exception 'Completá nombre, fecha de nacimiento, celular, objetivo y cómo nos conociste';
  end if;
  if p_nacimiento > current_date or p_nacimiento < current_date - interval '110 years' then
    raise exception 'Revisá la fecha de nacimiento';
  end if;
  if p_sexo is not null and p_sexo not in ('hombre', 'mujer') then raise exception 'Sexo inválido'; end if;
  if p_entrena is not null and p_entrena not in ('no', '1-2', '3-4', '5+') then raise exception 'Entrenamiento inválido'; end if;
  -- Sergio 19/12: una vez completos, los datos los cambia un host desde la ficha.
  if exists (select 1 from clientes where user_id = auth.uid() and acepto_terminos_at is not null and fecha_nacimiento is not null
             and coalesce(celular, '') <> '' and coalesce(cardinality(objetivos), 0) > 0 and como_nos_conocio is not null and sexo is not null) then
    raise exception 'Tus datos ya están cargados: si algo cambió, avisale al equipo de Simviosis';
  end if;
  update clientes set nombre = trim(p_nombre), fecha_nacimiento = p_nacimiento,
    edad = extract(year from age(current_date, p_nacimiento))::int,
    celular = trim(p_celular), objetivos = p_objetivos, como_nos_conocio = p_conocio,
    sexo = coalesce(p_sexo, sexo), entrena = coalesce(p_entrena, entrena),
    acepta_promos = coalesce(p_promos, acepta_promos),
    como_nos_conocio_otro = case when p_conocio = 'otro' then left(trim(p_conocio_otro), 120) end,
    acepto_terminos_at = case when p_acepta then coalesce(acepto_terminos_at, now()) else acepto_terminos_at end
  where user_id = auth.uid() returning * into c;
  if c.id is null then raise exception 'No encontramos tu ficha'; end if;
  return c;
end $$;
create or replace function public.resumen_diario(p_desde date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r jsonb;
begin
  if not es_host() then raise exception 'Solo hosts'; end if;
  with d as (
    select di.*, exists (select 1 from turnos t where t.cliente_id = di.cliente_id and t.fecha = di.fecha
                         and (t.estado = 'asistio' or (t.estado = 'reservado' and t.fecha < ahora_ar()::date))) as con_sesion
    from diario di join clientes c on c.id = di.cliente_id where di.fecha >= p_desde and c.sin_cargo is null)
  select jsonb_build_object(
    'registros', (select count(*) from d),
    'personas', (select count(distinct cliente_id) from d),
    'animo', (select round(avg(animo), 2) from d),
    'con_sesion', (select round(avg(animo), 2) from d where con_sesion),
    'n_con', (select count(*) from d where con_sesion),
    'sin_sesion', (select round(avg(animo), 2) from d where not con_sesion),
    'n_sin', (select count(*) from d where not con_sesion),
    'sueno', (select round(avg(sueno), 1) from d),
    'n_sueno', (select count(sueno) from d),
    'sueno_con', (select round(avg(sueno), 1) from d where con_sesion),
    'sueno_sin', (select round(avg(sueno), 1) from d where not con_sesion),
    'energia', (select round(avg(energia), 2) from d),
    'n_energia', (select count(energia) from d),
    'energia_con', (select round(avg(energia), 2) from d where con_sesion),
    'energia_sin', (select round(avg(energia), 2) from d where not con_sesion),
    'por_animo', (select coalesce(jsonb_object_agg(animo, n), '{}'::jsonb) from (select animo, count(*) n from d group by animo) x),
    'actividades', (select coalesce(jsonb_object_agg(a, jsonb_build_object('n', n, 'animo', prom)), '{}'::jsonb)
                    from (select a, count(*) n, round(avg(animo), 2) prom from d, unnest(actividades) a group by a) y)
  ) into r;
  return r;
end $$;
revoke execute on function public.resumen_diario(date) from public, anon;
revoke execute on function public.guardar_mis_datos(text, date, text, text[], boolean, text, text, text, boolean, text) from public, anon;
grant execute on function public.guardar_mis_datos(text, date, text, text[], boolean, text, text, text, boolean, text) to authenticated;

-- Sergio 20/12: cargar una sesión que ya se hizo y no se había reservado (cliente o personal).
-- Pasa por las mismas reglas de reservar (cupos, días del protocolo, horarios) pero en el pasado y queda "asistió".
create or replace function public.reservar(
  p_oferta text, p_fecha date, p_inicio int,
  p_cliente uuid default null, p_omitir int[] default '{}', p_libre uuid default null
) returns public.turnos
language plpgsql security definer set search_path = public as $$
declare
  v_host boolean := es_host();
  cid uuid := coalesce(case when v_host then p_cliente end, mi_cliente_id());
  c clientes; o ofertas; l libres; v_ks text[];
  v_src jsonb; v_bloque text;
  v_pasos jsonb; v_omitidos jsonb := '[]'::jsonb; v_tramos jsonb; v_plan boolean; v_motivo text; t turnos; v_nombre text; v_max int; v_pi date;
begin
  select * into c from clientes where id = cid;
  if c.id is null then raise exception 'No encontramos la ficha del cliente'; end if;
  if c.estado <> 'activo' then raise exception 'La cuenta todavía no está habilitada para reservar'; end if;
  if c.protocolo is not null and c.proximo_pago is not null and c.proximo_pago < ahora_ar()::date then
    raise exception 'Membresía vencida: hay que registrar el pago para volver a reservar';
  end if;
  if not v_host and minutos_hasta(p_fecha, p_inicio) < 0 and coalesce(current_setting('simviosis.hecha', true), '') <> '1' then raise exception 'Ese horario ya pasó'; end if;

  if p_libre is not null then
    select * into l from libres where id = p_libre and cliente_id = cid and usado_en is null for update;
    if l.id is null then raise exception 'Esa terapia libre ya no está disponible'; end if;
    if semana(p_fecha) <> l.semana then raise exception 'La terapia libre se usa en la misma semana'; end if;
    v_pasos := jsonb_build_array(l.paso); v_plan := false;
    v_nombre := (l.paso->>'label') || ' · libre de tu día';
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
    elsif p_oferta ~ '^combo:[a-z]+(,[a-z]+)+$' then
      -- Varias terapias sueltas juntas, en el orden elegido (Sergio 18/12).
      v_ks := string_to_array(substring(p_oferta from 7), ',');
      if cardinality(v_ks) > 6 or (select count(distinct k) from unnest(v_ks) k) <> cardinality(v_ks)
         or (select count(*) from unnest(v_ks) k join ofertas o2 on o2.id = 't-' || k and o2.protocolo_id is null) <> cardinality(v_ks) then
        raise exception 'Combinación de terapias inválida';
      end if;
      select jsonb_agg(e.x order by u.i, e.j) into v_src
        from unnest(v_ks) with ordinality u(k, i) join ofertas o2 on o2.id = 't-' || u.k
        cross join lateral jsonb_array_elements(o2.pasos) with ordinality e(x, j);
      select string_agg(o2.nombre, ' + ' order by u.i) into v_nombre
        from unnest(v_ks) with ordinality u(k, i) join ofertas o2 on o2.id = 't-' || u.k;
      v_plan := false;
    else
      select * into o from ofertas where id = p_oferta;
      if o.id is null then raise exception 'Terapia inexistente'; end if;
      v_plan := o.protocolo_id is not null;
      if v_plan and o.protocolo_id is distinct from c.protocolo then raise exception 'Ese día no es de tu protocolo'; end if;
      v_src := o.pasos; v_bloque := o.bloque;
    end if;
    select coalesce(jsonb_agg(x order by i), '[]'::jsonb) into v_pasos
      from jsonb_array_elements(v_src) with ordinality e(x, i) where not ((i - 1)::int = any(p_omitir));
    select coalesce(jsonb_agg(x order by i), '[]'::jsonb) into v_omitidos
      from jsonb_array_elements(v_src) with ordinality e(x, i) where (i - 1)::int = any(p_omitir);
    if jsonb_array_length(v_pasos) = 0 then raise exception 'Elegí al menos una terapia'; end if;
    if jsonb_array_length(v_omitidos) > 0 and not v_plan then raise exception 'Solo se pueden destildar terapias de un día del protocolo'; end if;
    v_nombre := case when v_plan then (select p.nombre from protocolos p where id = c.protocolo) || ' · ' || v_bloque else coalesce(o.nombre, v_nombre) end;
  end if;

  perform trabar_dia(p_fecha);
  v_max := coalesce(c.por_semana, (select por_semana from protocolos where id = c.protocolo), 3);
  if v_plan and c.acumula is not null then
    -- Sergio 19/12: cliente que puede acumular: tope por período de 30 días en vez de por semana.
    v_pi := periodo_inicio(c.proximo_pago, p_fecha);
    if (select count(*) from turnos where cliente_id = cid and del_plan and estado <> 'cancelado'
        and fecha >= v_pi and fecha < v_pi + 30) >= c.acumula then
      raise exception 'Ya usaste las % sesiones de ese mes', c.acumula;
    end if;
  elsif v_plan and (select count(*) from turnos where cliente_id = cid and del_plan and estado <> 'cancelado'
               and semana(fecha) = semana(p_fecha)) >= v_max then
    raise exception 'Ya usaste las % sesiones de esa semana', v_max;
  end if;
  -- Sergio 19/12: cada día del protocolo una vez por semana y como máximo una sesión del protocolo por día.
  if v_plan and exists (select 1 from turnos where cliente_id = cid and del_plan and estado <> 'cancelado' and fecha = p_fecha) then
    raise exception 'Ya tenés una sesión de tu protocolo ese día';
  end if;
  -- La regla del día repetido aplica si el protocolo tiene al menos tantos días como sesiones por semana
  -- (las membresías de una sola terapia tienen un único bloque que se repite).
  if v_plan and c.acumula is null and bloques_protocolo(cid, p_oferta) >= v_max and exists (select 1 from turnos where cliente_id = cid and del_plan and estado <> 'cancelado'
                        and oferta_id = p_oferta and semana(fecha) = semana(p_fecha)) then
    raise exception '% ya está reservado esa semana', v_bloque;
  end if;
  v_tramos := armar_tramos(v_pasos, p_inicio);
  -- Sergio 19/12: una persona no puede tener dos sesiones superpuestas.
  if exists (select 1 from turnos where cliente_id = cid and fecha = p_fecha and estado <> 'cancelado'
             and inicio < (v_tramos->-1->>'end')::int and fin > p_inicio) then
    raise exception 'Ya tenés otra sesión en ese horario';
  end if;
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
create or replace function public.cargar_hecha(
  p_oferta text, p_fecha date, p_inicio int, p_cliente uuid default null, p_omitir int[] default '{}'
) returns public.turnos
language plpgsql security definer set search_path = public as $$
declare t turnos; v int; v_err text := 'No encontramos un horario libre para cargarla';
begin
  if p_inicio is not null and minutos_hasta(p_fecha, p_inicio) > 0 then raise exception 'Elegí un día y una hora que ya pasaron'; end if;
  if p_fecha > ahora_ar()::date then raise exception 'Elegí un día que ya pasó'; end if;
  if not es_host() and p_fecha < ahora_ar()::date - 14 then raise exception 'Podés cargar sesiones de las últimas 2 semanas'; end if;
  perform set_config('simviosis.hecha', '1', true);
  if p_inicio is not null then
    t := reservar(p_oferta, p_fecha, p_inicio, p_cliente, p_omitir);
  else
    -- Sergio 20/12: el cliente solo toca "Ya lo hice" (hoy): buscamos el último horario válido que ya empezó.
    v := case when p_fecha < ahora_ar()::date then 1430 else (extract(hour from ahora_ar()) * 60 + extract(minute from ahora_ar()))::int / 10 * 10 end;
    while v >= 360 and t.id is null loop
      begin
        t := reservar(p_oferta, p_fecha, v, p_cliente, p_omitir);
      exception when others then v_err := sqlerrm; end;
      v := v - 10;
    end loop;
    if t.id is null then perform set_config('simviosis.hecha', '', true); raise exception '%', v_err; end if;
  end if;
  perform set_config('simviosis.hecha', '', true);
  update turnos set estado = 'asistio' where id = t.id returning * into t;
  return t;
end $$;
revoke execute on function public.cargar_hecha(text, date, int, uuid, int[]) from public, anon;
grant execute on function public.cargar_hecha(text, date, int, uuid, int[]) to authenticated;

-- Sergio 20/12: nombre propio para el protocolo personalizado de un cliente (lo ve el cliente y queda en sus sesiones).
alter table public.clientes add column if not exists protocolo_nombre text check (char_length(protocolo_nombre) <= 60);
create or replace function public.reservar(
  p_oferta text, p_fecha date, p_inicio int,
  p_cliente uuid default null, p_omitir int[] default '{}', p_libre uuid default null
) returns public.turnos
language plpgsql security definer set search_path = public as $$
declare
  v_host boolean := es_host();
  cid uuid := coalesce(case when v_host then p_cliente end, mi_cliente_id());
  c clientes; o ofertas; l libres; v_ks text[];
  v_src jsonb; v_bloque text;
  v_pasos jsonb; v_omitidos jsonb := '[]'::jsonb; v_tramos jsonb; v_plan boolean; v_motivo text; t turnos; v_nombre text; v_max int; v_pi date;
begin
  select * into c from clientes where id = cid;
  if c.id is null then raise exception 'No encontramos la ficha del cliente'; end if;
  if c.estado <> 'activo' then raise exception 'La cuenta todavía no está habilitada para reservar'; end if;
  if c.protocolo is not null and c.proximo_pago is not null and c.proximo_pago < ahora_ar()::date then
    raise exception 'Membresía vencida: hay que registrar el pago para volver a reservar';
  end if;
  if not v_host and minutos_hasta(p_fecha, p_inicio) < 0 and coalesce(current_setting('simviosis.hecha', true), '') <> '1' then raise exception 'Ese horario ya pasó'; end if;

  if p_libre is not null then
    select * into l from libres where id = p_libre and cliente_id = cid and usado_en is null for update;
    if l.id is null then raise exception 'Esa terapia libre ya no está disponible'; end if;
    if semana(p_fecha) <> l.semana then raise exception 'La terapia libre se usa en la misma semana'; end if;
    v_pasos := jsonb_build_array(l.paso); v_plan := false;
    v_nombre := (l.paso->>'label') || ' · libre de tu día';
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
    elsif p_oferta ~ '^combo:[a-z]+(,[a-z]+)+$' then
      -- Varias terapias sueltas juntas, en el orden elegido (Sergio 18/12).
      v_ks := string_to_array(substring(p_oferta from 7), ',');
      if cardinality(v_ks) > 6 or (select count(distinct k) from unnest(v_ks) k) <> cardinality(v_ks)
         or (select count(*) from unnest(v_ks) k join ofertas o2 on o2.id = 't-' || k and o2.protocolo_id is null) <> cardinality(v_ks) then
        raise exception 'Combinación de terapias inválida';
      end if;
      select jsonb_agg(e.x order by u.i, e.j) into v_src
        from unnest(v_ks) with ordinality u(k, i) join ofertas o2 on o2.id = 't-' || u.k
        cross join lateral jsonb_array_elements(o2.pasos) with ordinality e(x, j);
      select string_agg(o2.nombre, ' + ' order by u.i) into v_nombre
        from unnest(v_ks) with ordinality u(k, i) join ofertas o2 on o2.id = 't-' || u.k;
      v_plan := false;
    else
      select * into o from ofertas where id = p_oferta;
      if o.id is null then raise exception 'Terapia inexistente'; end if;
      v_plan := o.protocolo_id is not null;
      if v_plan and o.protocolo_id is distinct from c.protocolo then raise exception 'Ese día no es de tu protocolo'; end if;
      v_src := o.pasos; v_bloque := o.bloque;
    end if;
    select coalesce(jsonb_agg(x order by i), '[]'::jsonb) into v_pasos
      from jsonb_array_elements(v_src) with ordinality e(x, i) where not ((i - 1)::int = any(p_omitir));
    select coalesce(jsonb_agg(x order by i), '[]'::jsonb) into v_omitidos
      from jsonb_array_elements(v_src) with ordinality e(x, i) where (i - 1)::int = any(p_omitir);
    if jsonb_array_length(v_pasos) = 0 then raise exception 'Elegí al menos una terapia'; end if;
    if jsonb_array_length(v_omitidos) > 0 and not v_plan then raise exception 'Solo se pueden destildar terapias de un día del protocolo'; end if;
    v_nombre := case when v_plan then coalesce(nullif(trim(c.protocolo_nombre), ''), (select p.nombre from protocolos p where id = c.protocolo)) || ' · ' || v_bloque else coalesce(o.nombre, v_nombre) end;
  end if;

  perform trabar_dia(p_fecha);
  v_max := coalesce(c.por_semana, (select por_semana from protocolos where id = c.protocolo), 3);
  if v_plan and c.acumula is not null then
    -- Sergio 19/12: cliente que puede acumular: tope por período de 30 días en vez de por semana.
    v_pi := periodo_inicio(c.proximo_pago, p_fecha);
    if (select count(*) from turnos where cliente_id = cid and del_plan and estado <> 'cancelado'
        and fecha >= v_pi and fecha < v_pi + 30) >= c.acumula then
      raise exception 'Ya usaste las % sesiones de ese mes', c.acumula;
    end if;
  elsif v_plan and (select count(*) from turnos where cliente_id = cid and del_plan and estado <> 'cancelado'
               and semana(fecha) = semana(p_fecha)) >= v_max then
    raise exception 'Ya usaste las % sesiones de esa semana', v_max;
  end if;
  -- Sergio 19/12: cada día del protocolo una vez por semana y como máximo una sesión del protocolo por día.
  if v_plan and exists (select 1 from turnos where cliente_id = cid and del_plan and estado <> 'cancelado' and fecha = p_fecha) then
    raise exception 'Ya tenés una sesión de tu protocolo ese día';
  end if;
  -- La regla del día repetido aplica si el protocolo tiene al menos tantos días como sesiones por semana
  -- (las membresías de una sola terapia tienen un único bloque que se repite).
  if v_plan and c.acumula is null and bloques_protocolo(cid, p_oferta) >= v_max and exists (select 1 from turnos where cliente_id = cid and del_plan and estado <> 'cancelado'
                        and oferta_id = p_oferta and semana(fecha) = semana(p_fecha)) then
    raise exception '% ya está reservado esa semana', v_bloque;
  end if;
  v_tramos := armar_tramos(v_pasos, p_inicio);
  -- Sergio 19/12: una persona no puede tener dos sesiones superpuestas.
  if exists (select 1 from turnos where cliente_id = cid and fecha = p_fecha and estado <> 'cancelado'
             and inicio < (v_tramos->-1->>'end')::int and fin > p_inicio) then
    raise exception 'Ya tenés otra sesión en ese horario';
  end if;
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

-- Sergio 21/12: avisar también los cambios y cancelaciones.
-- · Cliente cancela o cambia → notificación a los hosts.
-- · Host mueve, cancela o elimina una sesión que venía → el cliente lo ve en su Inicio (tabla avisos) y,
--   si activó los avisos, le llega la notificación.
create table if not exists public.avisos (
  id uuid primary key default gen_random_uuid(),
  cliente_id uuid not null references public.clientes(id) on delete cascade,
  tipo text not null check (tipo in ('movida', 'cancelada')),
  nombre text not null,
  fecha_antes date not null,
  inicio_antes int not null,
  fecha date,
  inicio int,
  visto_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists avisos_cliente on public.avisos (cliente_id) where visto_at is null;
alter table public.avisos enable row level security;
drop policy if exists "ver avisos" on public.avisos;
create policy "ver avisos" on public.avisos for select using (cliente_id = public.mi_cliente_id());

create or replace function public.aviso_visto(p_id uuid) returns void
language sql security definer set search_path = public as $$
  update avisos set visto_at = now() where id = p_id and cliente_id = mi_cliente_id() and visto_at is null
$$;
revoke execute on function public.aviso_visto(uuid) from public, anon;
grant execute on function public.aviso_visto(uuid) to authenticated;

create or replace function public.avisar_cambio() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_host boolean; v_tipo text; v_quien text; c clientes;
begin
  -- Sin usuario (tareas automáticas o SQL a mano) o sesión que ya pasó o no estaba reservada: nada que avisar.
  if auth.uid() is null or old.estado <> 'reservado' or minutos_hasta(old.fecha, old.inicio) < 0 then return null; end if;
  if tg_op = 'DELETE' then v_tipo := 'cancelada';
  elsif new.estado = 'cancelado' then v_tipo := 'cancelada';
  elsif new.estado = 'reservado' and (new.fecha, new.inicio) is distinct from (old.fecha, old.inicio) then v_tipo := 'movida';
  else return null; end if;

  v_host := es_host();
  select * into c from clientes where id = old.cliente_id;
  -- Un aviso que falla nunca frena el cambio de la sesión.
  if v_host then
    -- Al dar de baja o borrar a alguien no se le avisa sesión por sesión; tampoco al host por las suyas.
    if c.id is null or c.estado = 'baja' or c.user_id is not distinct from auth.uid() then return null; end if;
    begin
      insert into avisos (cliente_id, tipo, nombre, fecha_antes, inicio_antes, fecha, inicio)
      values (old.cliente_id, v_tipo, old.nombre, old.fecha, old.inicio,
              case when v_tipo = 'movida' then new.fecha end, case when v_tipo = 'movida' then new.inicio end);
    exception when others then null;
    end;
  end if;
  begin
    if v_host and not exists (select 1 from push_suscripciones where cliente_id = old.cliente_id) then return null; end if;
    if not v_host and not exists (select 1 from push_hosts) then return null; end if;
    v_quien := coalesce(nullif(trim(c.nombre), ''), 'Un cliente');
    perform net.http_post(
      url := 'https://rzkxnjzuyiuunkgodhln.supabase.co/functions/v1/recordatorios',
      headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron-key', recordatorios_clave()),
      body := jsonb_build_object('tipo', 'cambio', 'para', case when v_host then 'cliente' else 'host' end, 'que', v_tipo,
        'turno', old.id, 'cliente', old.cliente_id, 'quien', v_quien, 'nombre', old.nombre,
        'fecha_antes', old.fecha, 'inicio_antes', old.inicio,
        'fecha', case when v_tipo = 'movida' then new.fecha end, 'inicio', case when v_tipo = 'movida' then new.inicio end),
      timeout_milliseconds := 10000);
  exception when others then null;
  end;
  return null;
end $$;
revoke execute on function public.avisar_cambio() from public, anon, authenticated;
drop trigger if exists avisar_cambio on public.turnos;
create trigger avisar_cambio after update of estado, fecha, inicio or delete on public.turnos
  for each row execute function public.avisar_cambio();

-- Reglas de Sergio 21/12: reservar solo dentro de la membresía y sin sesiones libres de más al cancelar.
create or replace function public.reservar(
  p_oferta text, p_fecha date, p_inicio int,
  p_cliente uuid default null, p_omitir int[] default '{}', p_libre uuid default null
) returns public.turnos
language plpgsql security definer set search_path = public as $$
declare
  v_host boolean := es_host();
  cid uuid := coalesce(case when v_host then p_cliente end, mi_cliente_id());
  c clientes; o ofertas; l libres; v_ks text[];
  v_src jsonb; v_bloque text;
  v_pasos jsonb; v_omitidos jsonb := '[]'::jsonb; v_tramos jsonb; v_plan boolean; v_motivo text; t turnos; v_nombre text; v_max int; v_pi date;
begin
  select * into c from clientes where id = cid;
  if c.id is null then raise exception 'No encontramos la ficha del cliente'; end if;
  if c.estado <> 'activo' then raise exception 'La cuenta todavía no está habilitada para reservar'; end if;
  if c.protocolo is not null and c.proximo_pago is not null and c.proximo_pago < ahora_ar()::date then
    raise exception 'Membresía vencida: hay que registrar el pago para volver a reservar';
  end if;
  -- Sergio 21/12: solo dentro de su membresía. Al registrar el pago (también por adelantado) se habilitan las fechas siguientes.
  if c.protocolo is not null and c.proximo_pago is not null and p_fecha > c.proximo_pago then
    raise exception 'La membresía vence el %: para reservar después de esa fecha hay que registrar el próximo pago', to_char(c.proximo_pago, 'DD/MM');
  end if;
  if not v_host and minutos_hasta(p_fecha, p_inicio) < 0 and coalesce(current_setting('simviosis.hecha', true), '') <> '1' then raise exception 'Ese horario ya pasó'; end if;

  if p_libre is not null then
    select * into l from libres where id = p_libre and cliente_id = cid and usado_en is null for update;
    if l.id is null then raise exception 'Esa terapia libre ya no está disponible'; end if;
    if semana(p_fecha) <> l.semana then raise exception 'La terapia libre se usa en la misma semana'; end if;
    v_pasos := jsonb_build_array(l.paso); v_plan := false;
    v_nombre := (l.paso->>'label') || ' · libre de tu día';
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
    elsif p_oferta ~ '^combo:[a-z]+(,[a-z]+)+$' then
      -- Varias terapias sueltas juntas, en el orden elegido (Sergio 18/12).
      v_ks := string_to_array(substring(p_oferta from 7), ',');
      if cardinality(v_ks) > 6 or (select count(distinct k) from unnest(v_ks) k) <> cardinality(v_ks)
         or (select count(*) from unnest(v_ks) k join ofertas o2 on o2.id = 't-' || k and o2.protocolo_id is null) <> cardinality(v_ks) then
        raise exception 'Combinación de terapias inválida';
      end if;
      select jsonb_agg(e.x order by u.i, e.j) into v_src
        from unnest(v_ks) with ordinality u(k, i) join ofertas o2 on o2.id = 't-' || u.k
        cross join lateral jsonb_array_elements(o2.pasos) with ordinality e(x, j);
      select string_agg(o2.nombre, ' + ' order by u.i) into v_nombre
        from unnest(v_ks) with ordinality u(k, i) join ofertas o2 on o2.id = 't-' || u.k;
      v_plan := false;
    else
      select * into o from ofertas where id = p_oferta;
      if o.id is null then raise exception 'Terapia inexistente'; end if;
      v_plan := o.protocolo_id is not null;
      if v_plan and o.protocolo_id is distinct from c.protocolo then raise exception 'Ese día no es de tu protocolo'; end if;
      v_src := o.pasos; v_bloque := o.bloque;
    end if;
    select coalesce(jsonb_agg(x order by i), '[]'::jsonb) into v_pasos
      from jsonb_array_elements(v_src) with ordinality e(x, i) where not ((i - 1)::int = any(p_omitir));
    select coalesce(jsonb_agg(x order by i), '[]'::jsonb) into v_omitidos
      from jsonb_array_elements(v_src) with ordinality e(x, i) where (i - 1)::int = any(p_omitir);
    if jsonb_array_length(v_pasos) = 0 then raise exception 'Elegí al menos una terapia'; end if;
    if jsonb_array_length(v_omitidos) > 0 and not v_plan then raise exception 'Solo se pueden destildar terapias de un día del protocolo'; end if;
    v_nombre := case when v_plan then coalesce(nullif(trim(c.protocolo_nombre), ''), (select p.nombre from protocolos p where id = c.protocolo)) || ' · ' || v_bloque else coalesce(o.nombre, v_nombre) end;
  end if;

  perform trabar_dia(p_fecha);
  v_max := coalesce(c.por_semana, (select por_semana from protocolos where id = c.protocolo), 3);
  if v_plan and c.acumula is not null then
    -- Sergio 19/12: cliente que puede acumular: tope por período de 30 días en vez de por semana.
    v_pi := periodo_inicio(c.proximo_pago, p_fecha);
    if (select count(*) from turnos where cliente_id = cid and del_plan and estado <> 'cancelado'
        and fecha >= v_pi and fecha < v_pi + 30) >= c.acumula then
      raise exception 'Ya usaste las % sesiones de ese mes', c.acumula;
    end if;
  elsif v_plan and (select count(*) from turnos where cliente_id = cid and del_plan and estado <> 'cancelado'
               and semana(fecha) = semana(p_fecha)) >= v_max then
    raise exception 'Ya usaste las % sesiones de esa semana', v_max;
  end if;
  -- Sergio 19/12: cada día del protocolo una vez por semana y como máximo una sesión del protocolo por día.
  if v_plan and exists (select 1 from turnos where cliente_id = cid and del_plan and estado <> 'cancelado' and fecha = p_fecha) then
    raise exception 'Ya tenés una sesión de tu protocolo ese día';
  end if;
  -- La regla del día repetido aplica si el protocolo tiene al menos tantos días como sesiones por semana
  -- (las membresías de una sola terapia tienen un único bloque que se repite).
  if v_plan and c.acumula is null and bloques_protocolo(cid, p_oferta) >= v_max and exists (select 1 from turnos where cliente_id = cid and del_plan and estado <> 'cancelado'
                        and oferta_id = p_oferta and semana(fecha) = semana(p_fecha)) then
    raise exception '% ya está reservado esa semana', v_bloque;
  end if;
  v_tramos := armar_tramos(v_pasos, p_inicio);
  -- Sergio 19/12: una persona no puede tener dos sesiones superpuestas.
  if exists (select 1 from turnos where cliente_id = cid and fecha = p_fecha and estado <> 'cancelado'
             and inicio < (v_tramos->-1->>'end')::int and fin > p_inicio) then
    raise exception 'Ya tenés otra sesión en ese horario';
  end if;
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
declare v_host boolean := es_host(); t turnos; v_tramos jsonb; v_motivo text; v_max int; c clientes; v_pi date;
begin
  select * into t from turnos where id = p_id;
  if t.id is null or (not v_host and t.cliente_id is distinct from mi_cliente_id()) then raise exception 'Sesión inexistente'; end if;
  if t.estado <> 'reservado' and not v_host then raise exception 'Esa sesión ya no se puede cambiar'; end if;
  if not v_host and minutos_hasta(t.fecha, t.inicio) < 120 then
    raise exception 'Faltan menos de 2 horas: ya no se puede cambiar';
  end if;
  if not v_host and minutos_hasta(p_fecha, p_inicio) < 0 then raise exception 'Ese horario ya pasó'; end if;
  select * into c from clientes where id = t.cliente_id;
  -- Sergio 21/12: solo dentro de su membresía.
  if c.protocolo is not null and c.proximo_pago is not null and p_fecha > c.proximo_pago then
    raise exception 'La membresía vence el %: para pasarla a después de esa fecha hay que registrar el próximo pago', to_char(c.proximo_pago, 'DD/MM');
  end if;
  -- Las libres se usan en su semana y las incluidas en el protocolo son una por semana.
  if exists (select 1 from libres where usado_en = t.id and semana <> semana(p_fecha)) then
    raise exception 'La terapia libre se usa en la misma semana';
  end if;
  if t.oferta_id ~ '^extra-[0-9]+$' and exists (select 1 from turnos where cliente_id = t.cliente_id and id <> t.id
      and oferta_id = t.oferta_id and estado <> 'cancelado' and semana(fecha) = semana(p_fecha)) then
    raise exception 'Esa sesión libre ya está usada esa semana';
  end if;
  v_max := coalesce(c.por_semana, (select por_semana from protocolos where id = c.protocolo), 3);
  if t.del_plan and c.acumula is not null then
    v_pi := periodo_inicio(c.proximo_pago, p_fecha);
    if (select count(*) from turnos where cliente_id = t.cliente_id and id <> t.id and del_plan and estado <> 'cancelado'
        and fecha >= v_pi and fecha < v_pi + 30) >= c.acumula then
      raise exception 'Ya hay % sesiones en ese mes', c.acumula;
    end if;
  elsif t.del_plan and semana(p_fecha) <> semana(t.fecha) and (select count(*) from turnos where cliente_id = t.cliente_id
      and del_plan and estado <> 'cancelado' and semana(fecha) = semana(p_fecha)) >= v_max then
    raise exception 'Ya hay % sesiones en esa semana', v_max;
  end if;
  if t.del_plan and exists (select 1 from turnos where cliente_id = t.cliente_id and id <> t.id and del_plan
      and estado <> 'cancelado' and fecha = p_fecha) then
    raise exception 'Ya hay una sesión del protocolo ese día';
  end if;
  if t.del_plan and c.acumula is null and bloques_protocolo(t.cliente_id, t.oferta_id) >= v_max and exists (select 1 from turnos where cliente_id = t.cliente_id and id <> t.id and del_plan
      and estado <> 'cancelado' and oferta_id = t.oferta_id and semana(fecha) = semana(p_fecha)) then
    raise exception 'Ese día del protocolo ya está reservado esa semana';
  end if;
  perform trabar_dia(least(p_fecha, t.fecha));
  perform trabar_dia(greatest(p_fecha, t.fecha));
  v_tramos := armar_tramos(t.pasos, p_inicio);
  if exists (select 1 from turnos where cliente_id = t.cliente_id and id <> t.id and fecha = p_fecha and estado <> 'cancelado'
             and inicio < (v_tramos->-1->>'end')::int and fin > p_inicio) then
    raise exception 'Ya hay otra sesión suya en ese horario';
  end if;
  v_motivo := chequear(p_fecha, v_tramos, t.id);
  if v_motivo is not null then raise exception 'No entra en ese horario (%)', v_motivo; end if;
  update turnos set fecha = p_fecha, inicio = p_inicio, fin = (v_tramos->-1->>'end')::int, tramos = v_tramos
    where id = p_id returning * into t;
  return t;
end $$;

create or replace function public.cancelar_turno(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_host boolean := es_host(); t turnos;
begin
  select * into t from turnos where id = p_id;
  if t.id is null or (not v_host and t.cliente_id is distinct from mi_cliente_id()) then raise exception 'Turno inexistente'; end if;
  if not v_host and (t.estado <> 'reservado' or minutos_hasta(t.fecha, t.inicio) < 120) then
    raise exception 'Faltan menos de 2 horas: ya no se puede cancelar';
  end if;
  -- Sergio 21/12: si cancela el día, se cancela también la sesión libre que salió de ahí.
  -- Si el cliente ya la hizo (o le falta menos de 2 horas), esa pasa a contar como la sesión de su plan.
  if not v_host then
    update turnos set del_plan = true where id in (select usado_en from libres where origen = p_id)
      and estado <> 'cancelado' and (estado <> 'reservado' or minutos_hasta(fecha, inicio) < 120);
  end if;
  update turnos set estado = 'cancelado' where id in (select usado_en from libres where origen = p_id)
    and estado = 'reservado' and not del_plan and minutos_hasta(fecha, inicio) >= 0;
  update turnos set estado = 'cancelado' where id = p_id;
  update libres set usado_en = null where usado_en = p_id;
  delete from libres where origen = p_id;
end $$;

create or replace function public.eliminar_turno(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not es_host() then raise exception 'Solo para hosts'; end if;
  update turnos set estado = 'cancelado' where id in (select usado_en from libres where origen = p_id)
    and estado = 'reservado' and minutos_hasta(fecha, inicio) >= 0;
  update libres set usado_en = null where usado_en = p_id;
  delete from turnos where id = p_id;
end $$;

-- Sergio 21/12: niveles de acceso para los hosts (los asigna el dueño) y registro de quién hizo qué.
--   dueño        todo: datos de clientes, pagos, precios, Números, equipo y registro.
--   total        agenda + protocolos estándar + textos y horarios recomendados (menos la seña, que lleva los datos de cobro).
--   agenda       dar, mover, marcar y eliminar sesiones; bloquear y abrir horarios.
--   ver          solo mirar la agenda y los bloqueos.
-- Ningún nivel, salvo el dueño, lee la ficha, el motivo de la sesión, los pagos ni las métricas.
-- es_host() pasa a significar "puede editar la agenda": las funciones de sesiones no cambian.

alter table public.hosts add column if not exists nivel text not null default 'ver' check (nivel in ('ver', 'agenda', 'total'));

create or replace function public.mi_nivel() returns text
language sql stable security definer set search_path = public as $$
  select case when dueno then 'dueno' else nivel end from public.hosts where email = public.mi_email() and public.mi_email() <> ''
$$;
create or replace function public.es_dueno() returns boolean
language sql stable security definer set search_path = public as $$ select coalesce(public.mi_nivel() = 'dueno', false) $$;
create or replace function public.es_editor() returns boolean
language sql stable security definer set search_path = public as $$ select coalesce(public.mi_nivel() in ('dueno', 'total'), false) $$;
create or replace function public.es_host() returns boolean
language sql stable security definer set search_path = public as $$ select coalesce(public.mi_nivel() in ('dueno', 'total', 'agenda'), false) $$;
create or replace function public.es_equipo() returns boolean
language sql stable security definer set search_path = public as $$ select public.mi_nivel() is not null $$;

-- ---------- Equipo: solo el dueño lo maneja, y a él no se lo puede tocar ----------
alter policy "hosts ven el equipo" on public.hosts using (es_dueno() or email = mi_email());
alter policy "hosts suman hosts" on public.hosts with check (es_dueno() and not dueno);
alter policy "hosts quitan hosts" on public.hosts using (es_dueno() and not dueno);
drop policy if exists "dueno cambia niveles" on public.hosts;
create policy "dueno cambia niveles" on public.hosts for update using (es_dueno() and not dueno) with check (es_dueno() and not dueno);

-- ---------- Datos de clientes y del negocio: solo el dueño ----------
alter policy "cliente ve su ficha" on public.clientes using (user_id = auth.uid() or es_dueno());
alter policy "host da altas" on public.clientes with check (es_dueno());
alter policy "host edita clientes" on public.clientes using (es_dueno()) with check (es_dueno());
alter policy "host borra clientes" on public.clientes using (es_dueno());
alter policy "ver turnos" on public.turnos using (cliente_id = mi_cliente_id() or es_dueno());
alter policy "ver registros" on public.registros using (cliente_id = mi_cliente_id() or es_dueno());
alter policy "ver encuestas" on public.encuestas using (cliente_id = mi_cliente_id() or es_dueno());
alter policy "host borra encuestas" on public.encuestas using (es_dueno());
alter policy "host ve pagos" on public.pagos using (es_dueno());
alter policy "host registra pagos" on public.pagos with check (es_dueno());
alter policy "host corrige pagos" on public.pagos using (es_dueno());
alter policy "host edita pagos" on public.pagos using (es_dueno()) with check (es_dueno());
alter policy "host ve precios" on public.precios using (es_dueno());
alter policy "host carga precios" on public.precios with check (es_dueno());
alter policy "host cambia precios" on public.precios using (es_dueno()) with check (es_dueno());
alter policy "host borra precios" on public.precios using (es_dueno());

-- ---------- Lo que hace falta para ver la agenda (solo terapias y fechas) ----------
alter policy "ver libres" on public.libres using (cliente_id = mi_cliente_id() or es_equipo());
alter policy "ver espera" on public.espera using (cliente_id = mi_cliente_id() or es_equipo());

-- ---------- Textos: el editor total los cambia, menos la seña (alias y link de pago) ----------
alter policy "host carga textos" on public.textos with check (es_dueno() or (es_editor() and id in ('antes_de_venir', 'franjas_pico')));
alter policy "host edita textos" on public.textos using (es_dueno() or (es_editor() and id in ('antes_de_venir', 'franjas_pico')))
  with check (es_dueno() or (es_editor() and id in ('antes_de_venir', 'franjas_pico')));

-- Estas dos cosas solo están en Supabase (las pruebas locales no las tienen).
do $$ begin
  if exists (select 1 from pg_policies where schemaname = 'public' and policyname = 'recordatorios_host') then
    execute 'alter policy "recordatorios_host" on public.recordatorios using (public.es_dueno())';
  end if;
  if exists (select 1 from pg_policies where schemaname = 'storage' and policyname = 'hosts ven consentimientos') then
    execute $p$alter policy "hosts ven consentimientos" on storage.objects using (bucket_id = 'consentimientos' and public.es_dueno())$p$;
    execute $p$alter policy "hosts suben consentimientos" on storage.objects with check (bucket_id = 'consentimientos' and public.es_dueno())$p$;
    execute $p$alter policy "hosts borran consentimientos" on storage.objects using (bucket_id = 'consentimientos' and public.es_dueno())$p$;
  end if;
end $$;

-- ---------- Funciones que pasan a ser del dueño o del editor total ----------
-- Se cambia solo el control de acceso sobre la versión vigente, para no pisar otras modificaciones.
do $$
declare x record; d text; n text;
begin
  for x in select * from (values
      ('borrar_cliente(uuid)', 'if not es_host()', 'if not es_dueno()'),
      ('registrar_pago(uuid,date)', 'if not es_host()', 'if not es_dueno()'),
      ('resumen_diario(date)', 'if not es_host()', 'if not es_dueno()'),
      ('guardar_protocolo(text,jsonb,integer,jsonb)', 'if not es_host()', 'if not es_editor()'),
      -- El motivo es un dato del cliente: al mover, no se le devuelve a quien no es dueño.
      ('mover_turno(uuid,date,integer)', E'returning * into t;\n  return t;',
       E'returning * into t;\n  if not es_dueno() and t.cliente_id is distinct from mi_cliente_id() then t.motivo := null; end if;\n  return t;')
    ) v(f, viejo, nuevo) loop
    d := pg_get_functiondef(('public.' || x.f)::regprocedure);
    if position(x.nuevo in d) > 0 then continue; end if;
    n := replace(d, x.viejo, x.nuevo);
    if n = d then raise exception 'No se pudo ajustar %', x.f; end if;
    execute n;
  end loop;
end $$;

-- ---------- Lectura acotada para el equipo ----------
-- Nombre, protocolo y hasta cuándo está habilitado. Sin mail, celular, datos personales, objetivos ni "sin cargo".
create or replace function public.equipo_clientes() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not es_equipo() then raise exception 'Solo para el equipo'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object(
      'id', c.id, 'nombre', coalesce(nullif(trim(c.nombre), ''), 'Sin nombre'), 'estado', c.estado, 'protocolo', c.protocolo,
      'protocolo_nombre', c.protocolo_nombre, 'proximo_pago', c.proximo_pago, 'bloques', c.bloques, 'por_semana', c.por_semana,
      'extras', c.extras, 'acumula', c.acumula)
      - case when es_host() then '{}'::text[] else array['protocolo', 'protocolo_nombre', 'proximo_pago', 'bloques', 'por_semana', 'extras', 'acumula'] end -- quien solo mira ve el nombre
      order by c.nombre), '[]'::jsonb)
    from clientes c where c.estado = 'activo'
      or exists (select 1 from turnos t where t.cliente_id = c.id and t.estado <> 'cancelado' and t.fecha >= ahora_ar()::date - 60));
end $$;

-- Sesiones sin el motivo. Con p_cliente, el historial de esa persona.
create or replace function public.equipo_turnos(p_desde date, p_cliente uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not es_equipo() then raise exception 'Solo para el equipo'; end if;
  return (select coalesce(jsonb_agg(to_jsonb(t) - 'motivo' - 'created_by' order by t.fecha, t.inicio), '[]'::jsonb)
    from turnos t where t.fecha >= p_desde and (p_cliente is null or t.cliente_id = p_cliente));
end $$;

-- Al bajar de nivel o quitar a alguien, sus dispositivos dejan de recibir avisos de reservas.
create or replace function public.al_cambiar_host() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'DELETE' then delete from push_hosts where email = old.email;
  elsif new.nivel = 'ver' and not new.dueno then delete from push_hosts where email = new.email; end if;
  return null;
end $$;
drop trigger if exists al_cambiar_host on public.hosts;
create trigger al_cambiar_host after update or delete on public.hosts for each row execute function public.al_cambiar_host();

-- =====================================================================
-- Registro de quién hizo qué. Lo escriben solo los disparadores; lo lee solo el dueño; nadie lo edita.
-- No guarda nombre ni mail del cliente: solo su id (si se borra la ficha, no quedan datos suyos).
-- =====================================================================
create table if not exists public.actividad (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),
  rol text not null, -- dueno · host · cliente · sistema
  quien text,        -- mail del host (vacío si fue un cliente o el sistema)
  quien_nombre text,
  accion text not null,
  detalle text,
  cliente_id uuid
);
alter table public.actividad enable row level security;
drop policy if exists "dueno ve el registro" on public.actividad;
create policy "dueno ve el registro" on public.actividad for select using (es_dueno());
revoke all on public.actividad from anon, authenticated;
grant select on public.actividad to authenticated;

create or replace function public.anotar(p_accion text, p_detalle text, p_cliente uuid default null) returns void
language plpgsql security definer set search_path = public as $$
declare h hosts;
begin
  select * into h from hosts where email = mi_email() and mi_email() <> '';
  insert into actividad (rol, quien, quien_nombre, accion, detalle, cliente_id)
  values (case when h.dueno then 'dueno' when h.email is not null then 'host' when auth.uid() is not null then 'cliente' else 'sistema' end,
          h.email, h.nombre, p_accion, left(p_detalle, 300), p_cliente);
end $$;

create or replace function public.registrar_actividad() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  n jsonb := case when tg_op <> 'DELETE' then to_jsonb(new) end;
  o jsonb := case when tg_op <> 'INSERT' then to_jsonb(old) end;
  r jsonb := coalesce(n, o);
  a text; d text; cli uuid; cuando text; campos text;
  etiquetas constant jsonb := '{"nombre":"nombre","email":"mail","celular":"celular","fecha_nacimiento":"nacimiento","sexo":"sexo","objetivos":"objetivos",
    "entrena":"entrenamiento","como_nos_conocio":"cómo nos conoció","estado":"estado","protocolo":"protocolo","protocolo_nombre":"nombre del protocolo",
    "bloques":"distribución","por_semana":"veces por semana","extras":"sesiones libres","acumula":"acumular sesiones","inicio_membresia":"inicio de membresía",
    "proximo_pago":"habilitado hasta","sin_cargo":"sin cargo"}';
begin
  if tg_op = 'UPDATE' and n = o then return null; end if;
  if tg_table_name in ('turnos', 'bloqueos', 'aperturas') then
    cuando := to_char((r->>'fecha')::date, 'DD/MM/YYYY') || case when (r->>'dia_entero')::boolean then ' todo el día'
      else ' ' || to_char(make_interval(mins => (r->>'inicio')::int), 'HH24:MI') end;
  end if;

  if tg_table_name = 'turnos' then
    cli := (r->>'cliente_id')::uuid; d := (r->>'nombre') || ' · ' || cuando;
    if tg_op = 'INSERT' then
      a := case when coalesce(current_setting('simviosis.hecha', true), '') = '1' then 'Cargó una sesión ya hecha' else 'Reservó' end;
    elsif tg_op = 'DELETE' then
      if not exists (select 1 from clientes where id = cli) then return null; end if; -- se borró la ficha entera
      a := 'Eliminó la sesión';
    elsif n->>'estado' <> o->>'estado' then
      if n->>'estado' = 'asistio' and new.created_at = now() then return null; end if; -- parte de "cargar ya hecha"
      a := case n->>'estado' when 'cancelado' then 'Canceló' when 'asistio' then 'Marcó que asistió' when 'ausente' then 'Marcó que no vino' else 'Desmarcó la asistencia' end;
    elsif n->>'fecha' <> o->>'fecha' or n->>'inicio' <> o->>'inicio' then
      a := 'Movió la sesión';
      d := (r->>'nombre') || ' · del ' || to_char((o->>'fecha')::date, 'DD/MM/YYYY') || ' ' || to_char(make_interval(mins => (o->>'inicio')::int), 'HH24:MI') || ' al ' || cuando;
    else return null; end if;

  elsif tg_table_name = 'clientes' then
    cli := (r->>'id')::uuid;
    if tg_op = 'DELETE' then a := case when es_equipo() then 'Eliminó la ficha de un cliente' else 'Borró su cuenta' end;
    elsif not es_equipo() then return null;
    elsif tg_op = 'INSERT' then a := 'Dio de alta a un cliente'; d := (select nombre from protocolos where id = n->>'protocolo');
    else
      a := case when n->>'estado' = o->>'estado' then 'Editó la ficha' when n->>'estado' = 'baja' then 'Dio de baja'
        when o->>'estado' = 'baja' then 'Reactivó' when n->>'estado' = 'activo' then 'Habilitó' else 'Editó la ficha' end;
      select string_agg((etiquetas->>k) || case when k = 'proximo_pago' then ' ' || coalesce(to_char((n->>k)::date, 'DD/MM/YYYY'), 'sin fecha')
          when k = 'protocolo' then ' ' || coalesce((select nombre from protocolos where id = n->>k), 'sin protocolo') else '' end, ', ')
        into campos from jsonb_object_keys(n) k where etiquetas ? k and k <> 'estado' and n->k is distinct from o->k;
      if campos is null and a = 'Editó la ficha' then return null; end if;
      d := campos;
    end if;

  elsif tg_table_name = 'pagos' then
    cli := (r->>'cliente_id')::uuid;
    a := case tg_op when 'INSERT' then 'Registró un pago' when 'UPDATE' then 'Corrigió un pago' else 'Eliminó un pago' end;
    d := '$' || coalesce(r->>'monto', '0') || ' · ' || to_char((r->>'fecha')::date, 'DD/MM/YYYY')
      || case when tg_op = 'UPDATE' and n->>'monto' <> o->>'monto' then ' (antes $' || (o->>'monto') || ')' else '' end;

  elsif tg_table_name = 'bloqueos' then
    a := case tg_op when 'INSERT' then 'Bloqueó' else 'Desbloqueó' end;
    d := cuando || case when (r->>'dia_entero')::boolean then '' else ' a ' || to_char(make_interval(mins => (r->>'fin')::int), 'HH24:MI')
      || ' · ' || coalesce((select nombre from recursos where id = r->>'recurso'), 'todo el centro') end;
  elsif tg_table_name = 'aperturas' then
    a := case tg_op when 'INSERT' then 'Abrió un horario extra' else 'Cerró un horario extra' end;
    d := cuando || ' a ' || to_char(make_interval(mins => (r->>'fin')::int), 'HH24:MI');

  elsif tg_table_name = 'hosts' then
    a := case tg_op when 'INSERT' then 'Sumó al equipo' when 'UPDATE' then 'Cambió el acceso' else 'Quitó del equipo' end;
    d := coalesce(nullif(r->>'nombre', ''), r->>'email') || case when tg_op = 'DELETE' then '' else ' · ' ||
      case r->>'nivel' when 'total' then 'editor total' when 'agenda' then 'editor de agenda' else 'solo mirar' end end;
  elsif tg_table_name = 'protocolos' then a := 'Editó un protocolo estándar'; d := r->>'nombre';
  elsif tg_table_name = 'precios' then
    if tg_op = 'UPDATE' and n - 'actualizado_at' = o - 'actualizado_at' then return null; end if;
    a := 'Cambió un precio'; d := (r->>'id') || ' · $' || coalesce(n->>'monto', '0');
  elsif tg_table_name = 'textos' then
    if tg_op = 'UPDATE' and n->>'contenido' = o->>'contenido' then return null; end if;
    a := 'Editó un texto'; d := case r->>'id' when 'antes_de_venir' then 'Detalles al venir' when 'sena_sueltas' then 'Seña de sueltas y pass day' when 'franjas_pico' then 'Horarios recomendados' else r->>'id' end;
  end if;
  perform anotar(a, d, cli);
  return null;
exception when others then
  raise warning 'registro de actividad: %', sqlerrm; -- el registro nunca frena una reserva
  return null;
end $$;

do $$ declare t text; begin
  foreach t in array array['turnos', 'clientes', 'pagos', 'bloqueos', 'aperturas', 'hosts', 'precios', 'textos', 'protocolos'] loop
    execute format('drop trigger if exists registrar_actividad on public.%I', t);
    execute format('create trigger registrar_actividad after %s on public.%I for each row execute function public.registrar_actividad()',
      case when t = 'protocolos' then 'update' else 'insert or update or delete' end, t);
  end loop;
end $$;

revoke execute on function public.anotar(text, text, uuid), public.registrar_actividad(), public.al_cambiar_host() from public, anon, authenticated;
revoke execute on function public.equipo_clientes(), public.equipo_turnos(date, uuid) from public, anon;
grant execute on function public.equipo_clientes(), public.equipo_turnos(date, uuid) to authenticated;

-- Sergio 22/12: más opciones para tocar en el diario ("Comí mal", etc.) y tope de largo para el texto del audio.
alter table public.diario drop constraint if exists diario_actividades_check;
alter table public.diario add constraint diario_actividades_check check (actividades <@ array['entrene', 'dormi', 'sano', 'trabajo', 'estres', 'medite', 'social', 'naturaleza', 'alcohol', 'pantallas', 'dolor', 'descanso',
  'comi_mal', 'dormi_mal', 'sedentario', 'fume', 'cafe', 'poca_agua']::text[]);
alter table public.diario drop constraint if exists diario_transcripcion_check;
alter table public.diario add constraint diario_transcripcion_check check (char_length(transcripcion) <= 10000);

-- Sergio 23/12: la membresía dura 30 días y puede tocar 5 semanas. Tope por período de 30 días
-- (alineado al vencimiento): 4 × sesiones por semana del plan, y 4 de cada libre incluida.
create or replace function public.reservar(
  p_oferta text, p_fecha date, p_inicio int,
  p_cliente uuid default null, p_omitir int[] default '{}', p_libre uuid default null
) returns public.turnos
language plpgsql security definer set search_path = public as $$
declare
  v_host boolean := es_host();
  cid uuid := coalesce(case when v_host then p_cliente end, mi_cliente_id());
  c clientes; o ofertas; l libres; v_ks text[];
  v_src jsonb; v_bloque text;
  v_pasos jsonb; v_omitidos jsonb := '[]'::jsonb; v_tramos jsonb; v_plan boolean; v_motivo text; t turnos; v_nombre text; v_max int; v_pi date;
begin
  select * into c from clientes where id = cid;
  if c.id is null then raise exception 'No encontramos la ficha del cliente'; end if;
  if c.estado <> 'activo' then raise exception 'La cuenta todavía no está habilitada para reservar'; end if;
  if c.protocolo is not null and c.proximo_pago is not null and c.proximo_pago < ahora_ar()::date then
    raise exception 'Membresía vencida: hay que registrar el pago para volver a reservar';
  end if;
  -- Sergio 21/12: solo dentro de su membresía. Al registrar el pago (también por adelantado) se habilitan las fechas siguientes.
  if c.protocolo is not null and c.proximo_pago is not null and p_fecha > c.proximo_pago then
    raise exception 'La membresía vence el %: para reservar después de esa fecha hay que registrar el próximo pago', to_char(c.proximo_pago, 'DD/MM');
  end if;
  if not v_host and minutos_hasta(p_fecha, p_inicio) < 0 and coalesce(current_setting('simviosis.hecha', true), '') <> '1' then raise exception 'Ese horario ya pasó'; end if;

  if p_libre is not null then
    select * into l from libres where id = p_libre and cliente_id = cid and usado_en is null for update;
    if l.id is null then raise exception 'Esa terapia libre ya no está disponible'; end if;
    if semana(p_fecha) <> l.semana then raise exception 'La terapia libre se usa en la misma semana'; end if;
    v_pasos := jsonb_build_array(l.paso); v_plan := false;
    v_nombre := (l.paso->>'label') || ' · libre de tu día';
  elsif p_oferta ~ '^extra-[0-9]+$' then
    -- Sesión libre semanal incluida en el protocolo: una por semana cada una, no se acumula.
    if c.protocolo is null then raise exception 'No tenés sesiones libres incluidas'; end if;
    v_src := coalesce(c.extras, (select extras from protocolos where id = c.protocolo)) -> substring(p_oferta from 7)::int;
    if v_src is null then raise exception 'Esa sesión libre no existe'; end if;
    if exists (select 1 from turnos where cliente_id = cid and oferta_id = p_oferta and estado <> 'cancelado' and semana(fecha) = semana(p_fecha)) then
      raise exception 'Ya usaste esa sesión libre esa semana';
    end if;
    -- Sergio 23/12: también las libres incluidas, como máximo 4 por período de 30 días.
    v_pi := periodo_inicio(c.proximo_pago, p_fecha);
    if (select count(*) from turnos where cliente_id = cid and oferta_id = p_oferta and estado <> 'cancelado'
        and fecha >= v_pi and fecha < v_pi + 30) >= 4 then
      raise exception 'Ya usaste las 4 de esa sesión libre en tu mes (del % al %)', to_char(v_pi, 'DD/MM'), to_char(v_pi + 29, 'DD/MM');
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
    elsif p_oferta ~ '^combo:[a-z]+(,[a-z]+)+$' then
      -- Varias terapias sueltas juntas, en el orden elegido (Sergio 18/12).
      v_ks := string_to_array(substring(p_oferta from 7), ',');
      if cardinality(v_ks) > 6 or (select count(distinct k) from unnest(v_ks) k) <> cardinality(v_ks)
         or (select count(*) from unnest(v_ks) k join ofertas o2 on o2.id = 't-' || k and o2.protocolo_id is null) <> cardinality(v_ks) then
        raise exception 'Combinación de terapias inválida';
      end if;
      select jsonb_agg(e.x order by u.i, e.j) into v_src
        from unnest(v_ks) with ordinality u(k, i) join ofertas o2 on o2.id = 't-' || u.k
        cross join lateral jsonb_array_elements(o2.pasos) with ordinality e(x, j);
      select string_agg(o2.nombre, ' + ' order by u.i) into v_nombre
        from unnest(v_ks) with ordinality u(k, i) join ofertas o2 on o2.id = 't-' || u.k;
      v_plan := false;
    else
      select * into o from ofertas where id = p_oferta;
      if o.id is null then raise exception 'Terapia inexistente'; end if;
      v_plan := o.protocolo_id is not null;
      if v_plan and o.protocolo_id is distinct from c.protocolo then raise exception 'Ese día no es de tu protocolo'; end if;
      v_src := o.pasos; v_bloque := o.bloque;
    end if;
    select coalesce(jsonb_agg(x order by i), '[]'::jsonb) into v_pasos
      from jsonb_array_elements(v_src) with ordinality e(x, i) where not ((i - 1)::int = any(p_omitir));
    select coalesce(jsonb_agg(x order by i), '[]'::jsonb) into v_omitidos
      from jsonb_array_elements(v_src) with ordinality e(x, i) where (i - 1)::int = any(p_omitir);
    if jsonb_array_length(v_pasos) = 0 then raise exception 'Elegí al menos una terapia'; end if;
    if jsonb_array_length(v_omitidos) > 0 and not v_plan then raise exception 'Solo se pueden destildar terapias de un día del protocolo'; end if;
    v_nombre := case when v_plan then coalesce(nullif(trim(c.protocolo_nombre), ''), (select p.nombre from protocolos p where id = c.protocolo)) || ' · ' || v_bloque else coalesce(o.nombre, v_nombre) end;
  end if;

  perform trabar_dia(p_fecha);
  v_max := coalesce(c.por_semana, (select por_semana from protocolos where id = c.protocolo), 3);
  if v_plan and c.acumula is not null then
    -- Sergio 19/12: cliente que puede acumular: tope por período de 30 días en vez de por semana.
    v_pi := periodo_inicio(c.proximo_pago, p_fecha);
    if (select count(*) from turnos where cliente_id = cid and del_plan and estado <> 'cancelado'
        and fecha >= v_pi and fecha < v_pi + 30) >= c.acumula then
      raise exception 'Ya usaste las % sesiones de ese mes', c.acumula;
    end if;
  elsif v_plan and (select count(*) from turnos where cliente_id = cid and del_plan and estado <> 'cancelado'
               and semana(fecha) = semana(p_fecha)) >= v_max then
    raise exception 'Ya usaste las % sesiones de esa semana', v_max;
  end if;
  -- Sergio 23/12: la membresía es de 30 días y puede tocar 5 semanas: tope de 4 semanas por período (4 × por semana).
  if v_plan and c.acumula is null then
    v_pi := periodo_inicio(c.proximo_pago, p_fecha);
    if (select count(*) from turnos where cliente_id = cid and del_plan and estado <> 'cancelado'
        and fecha >= v_pi and fecha < v_pi + 30) >= 4 * v_max then
      raise exception 'Ya usaste las % sesiones de tu mes (del % al %)', 4 * v_max, to_char(v_pi, 'DD/MM'), to_char(v_pi + 29, 'DD/MM');
    end if;
  end if;
  -- Sergio 19/12: cada día del protocolo una vez por semana y como máximo una sesión del protocolo por día.
  if v_plan and exists (select 1 from turnos where cliente_id = cid and del_plan and estado <> 'cancelado' and fecha = p_fecha) then
    raise exception 'Ya tenés una sesión de tu protocolo ese día';
  end if;
  -- La regla del día repetido aplica si el protocolo tiene al menos tantos días como sesiones por semana
  -- (las membresías de una sola terapia tienen un único bloque que se repite).
  if v_plan and c.acumula is null and bloques_protocolo(cid, p_oferta) >= v_max and exists (select 1 from turnos where cliente_id = cid and del_plan and estado <> 'cancelado'
                        and oferta_id = p_oferta and semana(fecha) = semana(p_fecha)) then
    raise exception '% ya está reservado esa semana', v_bloque;
  end if;
  v_tramos := armar_tramos(v_pasos, p_inicio);
  -- Sergio 19/12: una persona no puede tener dos sesiones superpuestas.
  if exists (select 1 from turnos where cliente_id = cid and fecha = p_fecha and estado <> 'cancelado'
             and inicio < (v_tramos->-1->>'end')::int and fin > p_inicio) then
    raise exception 'Ya tenés otra sesión en ese horario';
  end if;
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
declare v_host boolean := es_host(); t turnos; v_tramos jsonb; v_motivo text; v_max int; c clientes; v_pi date;
begin
  select * into t from turnos where id = p_id;
  if t.id is null or (not v_host and t.cliente_id is distinct from mi_cliente_id()) then raise exception 'Sesión inexistente'; end if;
  if t.estado <> 'reservado' and not v_host then raise exception 'Esa sesión ya no se puede cambiar'; end if;
  if not v_host and minutos_hasta(t.fecha, t.inicio) < 120 then
    raise exception 'Faltan menos de 2 horas: ya no se puede cambiar';
  end if;
  if not v_host and minutos_hasta(p_fecha, p_inicio) < 0 then raise exception 'Ese horario ya pasó'; end if;
  select * into c from clientes where id = t.cliente_id;
  -- Sergio 21/12: solo dentro de su membresía.
  if c.protocolo is not null and c.proximo_pago is not null and p_fecha > c.proximo_pago then
    raise exception 'La membresía vence el %: para pasarla a después de esa fecha hay que registrar el próximo pago', to_char(c.proximo_pago, 'DD/MM');
  end if;
  -- Las libres se usan en su semana y las incluidas en el protocolo son una por semana.
  if exists (select 1 from libres where usado_en = t.id and semana <> semana(p_fecha)) then
    raise exception 'La terapia libre se usa en la misma semana';
  end if;
  if t.oferta_id ~ '^extra-[0-9]+$' and exists (select 1 from turnos where cliente_id = t.cliente_id and id <> t.id
      and oferta_id = t.oferta_id and estado <> 'cancelado' and semana(fecha) = semana(p_fecha)) then
    raise exception 'Esa sesión libre ya está usada esa semana';
  end if;
  v_max := coalesce(c.por_semana, (select por_semana from protocolos where id = c.protocolo), 3);
  if t.del_plan and c.acumula is not null then
    v_pi := periodo_inicio(c.proximo_pago, p_fecha);
    if (select count(*) from turnos where cliente_id = t.cliente_id and id <> t.id and del_plan and estado <> 'cancelado'
        and fecha >= v_pi and fecha < v_pi + 30) >= c.acumula then
      raise exception 'Ya hay % sesiones en ese mes', c.acumula;
    end if;
  elsif t.del_plan and semana(p_fecha) <> semana(t.fecha) and (select count(*) from turnos where cliente_id = t.cliente_id
      and del_plan and estado <> 'cancelado' and semana(fecha) = semana(p_fecha)) >= v_max then
    raise exception 'Ya hay % sesiones en esa semana', v_max;
  end if;
  -- Sergio 23/12: tope de 4 semanas por período de 30 días (4 × por semana), también las libres incluidas (4).
  v_pi := periodo_inicio(c.proximo_pago, p_fecha);
  if t.del_plan and c.acumula is null and (select count(*) from turnos where cliente_id = t.cliente_id and id <> t.id and del_plan
      and estado <> 'cancelado' and fecha >= v_pi and fecha < v_pi + 30) >= 4 * v_max then
    raise exception 'Ya hay % sesiones en ese mes (del % al %)', 4 * v_max, to_char(v_pi, 'DD/MM'), to_char(v_pi + 29, 'DD/MM');
  end if;
  if t.oferta_id ~ '^extra-[0-9]+$' and (select count(*) from turnos where cliente_id = t.cliente_id and id <> t.id
      and oferta_id = t.oferta_id and estado <> 'cancelado' and fecha >= v_pi and fecha < v_pi + 30) >= 4 then
    raise exception 'Esa sesión libre ya se usó 4 veces en ese mes';
  end if;
  if t.del_plan and exists (select 1 from turnos where cliente_id = t.cliente_id and id <> t.id and del_plan
      and estado <> 'cancelado' and fecha = p_fecha) then
    raise exception 'Ya hay una sesión del protocolo ese día';
  end if;
  if t.del_plan and c.acumula is null and bloques_protocolo(t.cliente_id, t.oferta_id) >= v_max and exists (select 1 from turnos where cliente_id = t.cliente_id and id <> t.id and del_plan
      and estado <> 'cancelado' and oferta_id = t.oferta_id and semana(fecha) = semana(p_fecha)) then
    raise exception 'Ese día del protocolo ya está reservado esa semana';
  end if;
  perform trabar_dia(least(p_fecha, t.fecha));
  perform trabar_dia(greatest(p_fecha, t.fecha));
  v_tramos := armar_tramos(t.pasos, p_inicio);
  if exists (select 1 from turnos where cliente_id = t.cliente_id and id <> t.id and fecha = p_fecha and estado <> 'cancelado'
             and inicio < (v_tramos->-1->>'end')::int and fin > p_inicio) then
    raise exception 'Ya hay otra sesión suya en ese horario';
  end if;
  v_motivo := chequear(p_fecha, v_tramos, t.id);
  if v_motivo is not null then raise exception 'No entra en ese horario (%)', v_motivo; end if;
  update turnos set fecha = p_fecha, inicio = p_inicio, fin = (v_tramos->-1->>'end')::int, tramos = v_tramos
    where id = p_id returning * into t;
  if not es_dueno() and t.cliente_id is distinct from mi_cliente_id() then t.motivo := null; end if;
  return t;
end $$;

-- Sergio 24/12: el dueño puede dar y mover sesiones a cualquier hora (también de noche, al mediodía y los domingos).
-- Solo el dueño: clientes y resto del equipo siguen con el horario de siempre. Cupos y bloqueos valen para todos.
-- Una sesión puede pasar la medianoche (fin > 1440): los cupos miran también el día anterior y el siguiente.
create or replace function public.chequear(p_fecha date, p_tramos jsonb, p_ignorar uuid default null) returns text
language plpgsql stable security definer set search_path = public as $$
declare
  a int; z int; tr jsonb; r text; cap int; carga int; nombre_r text;
  -- "Ya lo hice" busca la hora sola: ahí también el dueño va por el horario normal.
  v_libre boolean := es_dueno() and coalesce(current_setting('simviosis.horario', true), '') <> '1';
begin
  if (not v_libre and cardinality(franjas(p_fecha)) = 0)
     or exists (select 1 from bloqueos where fecha = p_fecha and dia_entero) then
    return 'cerrado';
  end if;
  a := (p_tramos->0->>'start')::int;
  z := (p_tramos->-1->>'end')::int;
  if a < 0 or a >= 1440
     or (not v_libre and not exists (select 1 from unnest(franjas(p_fecha)) f where a >= lower(f) and z <= upper(f))) then
    return 'fuera de horario';
  end if;
  for tr in select * from jsonb_array_elements(p_tramos) loop
    for r in select * from jsonb_array_elements_text(tr->'res') loop
      select cupo, corto into cap, nombre_r from recursos where id = r;
      if cap is null then return 'equipo desconocido'; end if;
      if exists (select 1 from bloqueos b where b.fecha between p_fecha and p_fecha + 1 and not b.dia_entero
                 and (b.recurso = 'all' or b.recurso = r)
                 and b.inicio + (b.fecha - p_fecha) * 1440 < (tr->>'end')::int
                 and b.fin + (b.fecha - p_fecha) * 1440 > (tr->>'start')::int) then
        return nombre_r || ' bloqueado';
      end if;
      -- Ocupación máxima del equipo dentro del tramo.
      with seg as (
        select greatest((x->>'start')::int + d.m, (tr->>'start')::int) s, least((x->>'end')::int + d.m, (tr->>'end')::int) e
        from turnos t cross join lateral (select (t.fecha - p_fecha) * 1440 m) d, jsonb_array_elements(t.tramos) x
        where t.fecha between p_fecha - 1 and p_fecha + 1 and t.estado <> 'cancelado' and t.id is distinct from p_ignorar
          and x->'res' ? r
          and (x->>'start')::int + d.m < (tr->>'end')::int and (x->>'end')::int + d.m > (tr->>'start')::int
      )
      select coalesce(max((select count(*) from seg s2 where s2.s <= p.s and s2.e > p.s)), 0)
        into carga from seg p;
      if carga + 1 > cap then return nombre_r || ' completo'; end if;
    end loop;
  end loop;
  return null;
end $$;
revoke execute on function public.chequear(date, jsonb, uuid) from public, anon, authenticated;

create or replace function public.cargar_hecha(
  p_oferta text, p_fecha date, p_inicio int, p_cliente uuid default null, p_omitir int[] default '{}'
) returns public.turnos
language plpgsql security definer set search_path = public as $$
declare t turnos; v int; v_err text := 'No encontramos un horario libre para cargarla';
begin
  if p_inicio is not null and minutos_hasta(p_fecha, p_inicio) > 0 then raise exception 'Elegí un día y una hora que ya pasaron'; end if;
  if p_fecha > ahora_ar()::date then raise exception 'Elegí un día que ya pasó'; end if;
  if not es_host() and p_fecha < ahora_ar()::date - 14 then raise exception 'Podés cargar sesiones de las últimas 2 semanas'; end if;
  perform set_config('simviosis.hecha', '1', true);
  if p_inicio is not null then
    t := reservar(p_oferta, p_fecha, p_inicio, p_cliente, p_omitir);
  else
    -- Sergio 20/12: el cliente solo toca "Ya lo hice" (hoy): buscamos el último horario válido que ya empezó.
    v := case when p_fecha < ahora_ar()::date then 1430 else (extract(hour from ahora_ar()) * 60 + extract(minute from ahora_ar()))::int / 10 * 10 end;
    perform set_config('simviosis.horario', '1', true);
    while v >= 360 and t.id is null loop
      begin
        t := reservar(p_oferta, p_fecha, v, p_cliente, p_omitir);
      exception when others then v_err := sqlerrm; end;
      v := v - 10;
    end loop;
    perform set_config('simviosis.horario', '', true);
    if t.id is null then perform set_config('simviosis.hecha', '', true); raise exception '%', v_err; end if;
  end if;
  perform set_config('simviosis.hecha', '', true);
  update turnos set estado = 'asistio' where id = t.id returning * into t;
  return t;
end $$;
revoke execute on function public.cargar_hecha(text, date, int, uuid, int[]) from public, anon;
grant execute on function public.cargar_hecha(text, date, int, uuid, int[]) to authenticated;

-- Sergio 24/12: las sesiones que el dueño da fuera de horario no entran en las estadísticas (Números).
-- Queda marcado en la sesión al darla o moverla, así no cambia si después se abre o cierra un horario extra.
alter table public.turnos add column if not exists fuera_horario boolean not null default false;
create or replace function public.marcar_fuera_horario() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.fuera_horario := not exists (select 1 from unnest(franjas(new.fecha)) f where new.inicio >= lower(f) and new.fin <= upper(f));
  return new;
end $$;
revoke execute on function public.marcar_fuera_horario() from public, anon, authenticated;
drop trigger if exists marcar_fuera_horario on public.turnos;
create trigger marcar_fuera_horario before insert or update of fecha, inicio, fin on public.turnos
  for each row execute function public.marcar_fuera_horario();

-- Sergio 26/12: el dueño le agrega sesiones sueltas a un cliente con protocolo sin cobrárselas.
-- Es por sesión: el cliente sigue pagando su membresía y la sesión no suma en la facturación.
-- (Otra cosa es clientes.sin_cargo, que es para quien no paga nada.)
alter table public.turnos add column if not exists sin_cargo boolean not null default false;

create or replace function public.turno_sin_cargo(p_id uuid, p_si boolean) returns void
language plpgsql security definer set search_path = public as $$
declare t turnos;
begin
  if not es_dueno() then raise exception 'Solo el dueño puede cambiar si una sesión se cobra'; end if;
  select * into t from turnos where id = p_id;
  if t.id is null then raise exception 'Sesión inexistente'; end if;
  if t.del_plan then raise exception 'Esa sesión es del protocolo, no se cobra aparte'; end if;
  if t.sin_cargo = coalesce(p_si, false) then return; end if;
  update turnos set sin_cargo = coalesce(p_si, false) where id = p_id;
  perform anotar(case when p_si then 'Marcó la sesión sin cobrar' else 'Marcó la sesión para cobrar' end,
    t.nombre || ' · ' || to_char(t.fecha, 'DD/MM/YYYY') || ' ' || to_char(make_interval(mins => t.inicio), 'HH24:MI'), t.cliente_id);
end $$;
revoke execute on function public.turno_sin_cargo(uuid, boolean) from public, anon;
grant execute on function public.turno_sin_cargo(uuid, boolean) to authenticated;

-- El equipo no ve qué se cobra y qué no (igual que el motivo).
create or replace function public.equipo_turnos(p_desde date, p_cliente uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not es_equipo() then raise exception 'Solo para el equipo'; end if;
  return (select coalesce(jsonb_agg(to_jsonb(t) - 'motivo' - 'created_by' - 'sin_cargo' order by t.fecha, t.inicio), '[]'::jsonb)
    from turnos t where t.fecha >= p_desde and (p_cliente is null or t.cliente_id = p_cliente));
end $$;

-- Sergio 26/12: vino, pero no hizo alguna terapia. El host la saca de la sesión y elige si le queda libre esa semana o no.
-- La sesión sigue contando una vez; la terapia sacada deja de sumar minutos en su evolución y en Números.
-- no_hechas: [{ i: lugar en la sesión original, paso, libre: id en libres o null }]
alter table public.turnos add column if not exists no_hechas jsonb not null default '[]'::jsonb;

-- p_i es el lugar de la terapia en la sesión original (desde 0). p_sacar false = volver a ponerla.
create or replace function public.terapia_no_hecha(p_id uuid, p_i int, p_sacar boolean, p_libre boolean default false) returns public.turnos
language plpgsql security definer set search_path = public as $$
declare t turnos; v_todos jsonb := '[]'::jsonb; v_no jsonb; v_uno jsonb; v_pasos jsonb; v_tramos jsonb; v_libre uuid; v_motivo text; j int := 0; n int;
begin
  if not es_host() then raise exception 'Solo para hosts'; end if;
  select * into t from turnos where id = p_id;
  if t.id is null then raise exception 'Sesión inexistente'; end if;
  perform trabar_dia(t.fecha);
  select * into t from turnos where id = p_id for update;
  if t.id is null then raise exception 'Sesión inexistente'; end if;
  if t.estado not in ('asistio', 'reservado') or (t.estado = 'reservado' and minutos_hasta(t.fecha, t.inicio) > 0) then
    raise exception 'Solo se puede en una sesión a la que vino';
  end if;

  -- Rearma la sesión original intercalando lo que se había sacado.
  v_no := t.no_hechas;
  n := jsonb_array_length(t.pasos) + jsonb_array_length(v_no);
  for k in 0 .. n - 1 loop
    select x->'paso' into v_uno from jsonb_array_elements(v_no) x where (x->>'i')::int = k;
    if v_uno is null then v_uno := t.pasos->j; j := j + 1; end if;
    v_todos := v_todos || jsonb_build_array(v_uno);
  end loop;
  if p_i is null or p_i < 0 or p_i >= n then raise exception 'Esa terapia no es de la sesión'; end if;
  select x into v_uno from jsonb_array_elements(v_no) x where (x->>'i')::int = p_i;

  if p_sacar then
    if v_uno is not null then return t; end if;
    if jsonb_array_length(t.pasos) < 2 then raise exception 'Es la única terapia de la sesión: si no la hizo, marcá "No vino" o eliminá la sesión'; end if;
    if p_libre then
      if not t.del_plan then raise exception 'Solo las terapias de un día del protocolo quedan libres'; end if;
      if semana(t.fecha) < semana(ahora_ar()::date) then raise exception 'Esa semana ya terminó: la terapia no puede quedar libre'; end if;
      insert into libres (cliente_id, semana, paso, origen) values (t.cliente_id, semana(t.fecha), v_todos->p_i, t.id) returning id into v_libre;
    end if;
    v_no := v_no || jsonb_build_array(jsonb_build_object('i', p_i, 'paso', v_todos->p_i, 'libre', v_libre));
  else
    if v_uno is null then return t; end if;
    if v_uno->>'libre' is not null then
      if exists (select 1 from libres where id = (v_uno->>'libre')::uuid and usado_en is not null) then
        raise exception 'Ya reservó esa terapia libre: primero eliminá esa otra sesión';
      end if;
      delete from libres where id = (v_uno->>'libre')::uuid;
    end if;
    select coalesce(jsonb_agg(x), '[]'::jsonb) into v_no from jsonb_array_elements(v_no) x where (x->>'i')::int <> p_i;
  end if;

  -- Los horarios de las demás no se corren: quedan como estaban en la agenda.
  select jsonb_agg(s.x order by s.o), jsonb_agg(m.x order by s.o) into v_pasos, v_tramos
    from jsonb_array_elements(v_todos) with ordinality s(x, o)
    join jsonb_array_elements(armar_tramos(v_todos, t.inicio)) with ordinality m(x, o) on m.o = s.o
    where not exists (select 1 from jsonb_array_elements(v_no) q where (q->>'i')::int = s.o - 1);
  if not p_sacar then
    v_motivo := chequear(t.fecha, v_tramos, t.id);
    if v_motivo like '% completo' then raise exception 'Ese lugar ya lo ocupó otra persona (%)', v_motivo; end if;
  end if;
  update turnos set pasos = v_pasos, tramos = v_tramos, no_hechas = v_no where id = t.id returning * into t;
  perform anotar(case when p_sacar then 'Sacó una terapia que no hizo' else 'Volvió a poner una terapia' end,
    (v_todos->p_i->>'label') || case when p_libre and p_sacar then ' (queda libre)' else '' end || ' · ' || t.nombre || ' · '
      || to_char(t.fecha, 'DD/MM/YYYY') || ' ' || to_char(make_interval(mins => t.inicio), 'HH24:MI'), t.cliente_id);
  return t;
end $$;
revoke execute on function public.terapia_no_hecha(uuid, int, boolean, boolean) from public, anon;
grant execute on function public.terapia_no_hecha(uuid, int, boolean, boolean) to authenticated;

-- Si se le sacó una terapia es porque vino: para marcar "No vino" primero hay que volver a ponerla.
create or replace function public.marcar_turno(p_id uuid, p_estado text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not es_host() then raise exception 'Solo para hosts'; end if;
  if p_estado not in ('reservado', 'asistio', 'ausente') then raise exception 'Estado inválido'; end if;
  if p_estado = 'ausente' and exists (select 1 from turnos where id = p_id and no_hechas <> '[]'::jsonb) then
    raise exception 'A esta sesión le sacaste una terapia: volvé a ponerla antes de marcar que no vino';
  end if;
  update turnos set estado = p_estado where id = p_id and estado <> 'cancelado';
end $$;

-- Sergio 27/12: con la membresía vencida se puede reservar y mover igual, también para fechas posteriores al vencimiento.
-- La app le avisa al cliente que tiene que abonar y el host lo ve marcado. Reemplaza el bloqueo del 21/12.
-- Siguen valiendo los topes por semana y por período de 30 días. Lo demás de las dos funciones queda igual.
create or replace function public.reservar(
  p_oferta text, p_fecha date, p_inicio int,
  p_cliente uuid default null, p_omitir int[] default '{}', p_libre uuid default null
) returns public.turnos
language plpgsql security definer set search_path = public as $$
declare
  v_host boolean := es_host();
  cid uuid := coalesce(case when v_host then p_cliente end, mi_cliente_id());
  c clientes; o ofertas; l libres; v_ks text[];
  v_src jsonb; v_bloque text;
  v_pasos jsonb; v_omitidos jsonb := '[]'::jsonb; v_tramos jsonb; v_plan boolean; v_motivo text; t turnos; v_nombre text; v_max int; v_pi date;
begin
  select * into c from clientes where id = cid;
  if c.id is null then raise exception 'No encontramos la ficha del cliente'; end if;
  if c.estado <> 'activo' then raise exception 'La cuenta todavía no está habilitada para reservar'; end if;
  if not v_host and minutos_hasta(p_fecha, p_inicio) < 0 and coalesce(current_setting('simviosis.hecha', true), '') <> '1' then raise exception 'Ese horario ya pasó'; end if;

  if p_libre is not null then
    select * into l from libres where id = p_libre and cliente_id = cid and usado_en is null for update;
    if l.id is null then raise exception 'Esa terapia libre ya no está disponible'; end if;
    if semana(p_fecha) <> l.semana then raise exception 'La terapia libre se usa en la misma semana'; end if;
    v_pasos := jsonb_build_array(l.paso); v_plan := false;
    v_nombre := (l.paso->>'label') || ' · libre de tu día';
  elsif p_oferta ~ '^extra-[0-9]+$' then
    -- Sesión libre semanal incluida en el protocolo: una por semana cada una, no se acumula.
    if c.protocolo is null then raise exception 'No tenés sesiones libres incluidas'; end if;
    v_src := coalesce(c.extras, (select extras from protocolos where id = c.protocolo)) -> substring(p_oferta from 7)::int;
    if v_src is null then raise exception 'Esa sesión libre no existe'; end if;
    if exists (select 1 from turnos where cliente_id = cid and oferta_id = p_oferta and estado <> 'cancelado' and semana(fecha) = semana(p_fecha)) then
      raise exception 'Ya usaste esa sesión libre esa semana';
    end if;
    -- Sergio 23/12: también las libres incluidas, como máximo 4 por período de 30 días.
    v_pi := periodo_inicio(c.proximo_pago, p_fecha);
    if (select count(*) from turnos where cliente_id = cid and oferta_id = p_oferta and estado <> 'cancelado'
        and fecha >= v_pi and fecha < v_pi + 30) >= 4 then
      raise exception 'Ya usaste las 4 de esa sesión libre en tu mes (del % al %)', to_char(v_pi, 'DD/MM'), to_char(v_pi + 29, 'DD/MM');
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
    elsif p_oferta ~ '^combo:[a-z]+(,[a-z]+)+$' then
      -- Varias terapias sueltas juntas, en el orden elegido (Sergio 18/12).
      v_ks := string_to_array(substring(p_oferta from 7), ',');
      if cardinality(v_ks) > 6 or (select count(distinct k) from unnest(v_ks) k) <> cardinality(v_ks)
         or (select count(*) from unnest(v_ks) k join ofertas o2 on o2.id = 't-' || k and o2.protocolo_id is null) <> cardinality(v_ks) then
        raise exception 'Combinación de terapias inválida';
      end if;
      select jsonb_agg(e.x order by u.i, e.j) into v_src
        from unnest(v_ks) with ordinality u(k, i) join ofertas o2 on o2.id = 't-' || u.k
        cross join lateral jsonb_array_elements(o2.pasos) with ordinality e(x, j);
      select string_agg(o2.nombre, ' + ' order by u.i) into v_nombre
        from unnest(v_ks) with ordinality u(k, i) join ofertas o2 on o2.id = 't-' || u.k;
      v_plan := false;
    else
      select * into o from ofertas where id = p_oferta;
      if o.id is null then raise exception 'Terapia inexistente'; end if;
      v_plan := o.protocolo_id is not null;
      if v_plan and o.protocolo_id is distinct from c.protocolo then raise exception 'Ese día no es de tu protocolo'; end if;
      v_src := o.pasos; v_bloque := o.bloque;
    end if;
    select coalesce(jsonb_agg(x order by i), '[]'::jsonb) into v_pasos
      from jsonb_array_elements(v_src) with ordinality e(x, i) where not ((i - 1)::int = any(p_omitir));
    select coalesce(jsonb_agg(x order by i), '[]'::jsonb) into v_omitidos
      from jsonb_array_elements(v_src) with ordinality e(x, i) where (i - 1)::int = any(p_omitir);
    if jsonb_array_length(v_pasos) = 0 then raise exception 'Elegí al menos una terapia'; end if;
    if jsonb_array_length(v_omitidos) > 0 and not v_plan then raise exception 'Solo se pueden destildar terapias de un día del protocolo'; end if;
    v_nombre := case when v_plan then coalesce(nullif(trim(c.protocolo_nombre), ''), (select p.nombre from protocolos p where id = c.protocolo)) || ' · ' || v_bloque else coalesce(o.nombre, v_nombre) end;
  end if;

  perform trabar_dia(p_fecha);
  v_max := coalesce(c.por_semana, (select por_semana from protocolos where id = c.protocolo), 3);
  if v_plan and c.acumula is not null then
    -- Sergio 19/12: cliente que puede acumular: tope por período de 30 días en vez de por semana.
    v_pi := periodo_inicio(c.proximo_pago, p_fecha);
    if (select count(*) from turnos where cliente_id = cid and del_plan and estado <> 'cancelado'
        and fecha >= v_pi and fecha < v_pi + 30) >= c.acumula then
      raise exception 'Ya usaste las % sesiones de ese mes', c.acumula;
    end if;
  elsif v_plan and (select count(*) from turnos where cliente_id = cid and del_plan and estado <> 'cancelado'
               and semana(fecha) = semana(p_fecha)) >= v_max then
    raise exception 'Ya usaste las % sesiones de esa semana', v_max;
  end if;
  -- Sergio 23/12: la membresía es de 30 días y puede tocar 5 semanas: tope de 4 semanas por período (4 × por semana).
  if v_plan and c.acumula is null then
    v_pi := periodo_inicio(c.proximo_pago, p_fecha);
    if (select count(*) from turnos where cliente_id = cid and del_plan and estado <> 'cancelado'
        and fecha >= v_pi and fecha < v_pi + 30) >= 4 * v_max then
      raise exception 'Ya usaste las % sesiones de tu mes (del % al %)', 4 * v_max, to_char(v_pi, 'DD/MM'), to_char(v_pi + 29, 'DD/MM');
    end if;
  end if;
  -- Sergio 19/12: cada día del protocolo una vez por semana y como máximo una sesión del protocolo por día.
  if v_plan and exists (select 1 from turnos where cliente_id = cid and del_plan and estado <> 'cancelado' and fecha = p_fecha) then
    raise exception 'Ya tenés una sesión de tu protocolo ese día';
  end if;
  -- La regla del día repetido aplica si el protocolo tiene al menos tantos días como sesiones por semana
  -- (las membresías de una sola terapia tienen un único bloque que se repite).
  if v_plan and c.acumula is null and bloques_protocolo(cid, p_oferta) >= v_max and exists (select 1 from turnos where cliente_id = cid and del_plan and estado <> 'cancelado'
                        and oferta_id = p_oferta and semana(fecha) = semana(p_fecha)) then
    raise exception '% ya está reservado esa semana', v_bloque;
  end if;
  v_tramos := armar_tramos(v_pasos, p_inicio);
  -- Sergio 19/12: una persona no puede tener dos sesiones superpuestas.
  if exists (select 1 from turnos where cliente_id = cid and fecha = p_fecha and estado <> 'cancelado'
             and inicio < (v_tramos->-1->>'end')::int and fin > p_inicio) then
    raise exception 'Ya tenés otra sesión en ese horario';
  end if;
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
declare v_host boolean := es_host(); t turnos; v_tramos jsonb; v_motivo text; v_max int; c clientes; v_pi date;
begin
  select * into t from turnos where id = p_id;
  if t.id is null or (not v_host and t.cliente_id is distinct from mi_cliente_id()) then raise exception 'Sesión inexistente'; end if;
  if t.estado <> 'reservado' and not v_host then raise exception 'Esa sesión ya no se puede cambiar'; end if;
  if not v_host and minutos_hasta(t.fecha, t.inicio) < 120 then
    raise exception 'Faltan menos de 2 horas: ya no se puede cambiar';
  end if;
  if not v_host and minutos_hasta(p_fecha, p_inicio) < 0 then raise exception 'Ese horario ya pasó'; end if;
  select * into c from clientes where id = t.cliente_id;
  -- Las libres se usan en su semana y las incluidas en el protocolo son una por semana.
  if exists (select 1 from libres where usado_en = t.id and semana <> semana(p_fecha)) then
    raise exception 'La terapia libre se usa en la misma semana';
  end if;
  if t.oferta_id ~ '^extra-[0-9]+$' and exists (select 1 from turnos where cliente_id = t.cliente_id and id <> t.id
      and oferta_id = t.oferta_id and estado <> 'cancelado' and semana(fecha) = semana(p_fecha)) then
    raise exception 'Esa sesión libre ya está usada esa semana';
  end if;
  v_max := coalesce(c.por_semana, (select por_semana from protocolos where id = c.protocolo), 3);
  if t.del_plan and c.acumula is not null then
    v_pi := periodo_inicio(c.proximo_pago, p_fecha);
    if (select count(*) from turnos where cliente_id = t.cliente_id and id <> t.id and del_plan and estado <> 'cancelado'
        and fecha >= v_pi and fecha < v_pi + 30) >= c.acumula then
      raise exception 'Ya hay % sesiones en ese mes', c.acumula;
    end if;
  elsif t.del_plan and semana(p_fecha) <> semana(t.fecha) and (select count(*) from turnos where cliente_id = t.cliente_id
      and del_plan and estado <> 'cancelado' and semana(fecha) = semana(p_fecha)) >= v_max then
    raise exception 'Ya hay % sesiones en esa semana', v_max;
  end if;
  -- Sergio 23/12: tope de 4 semanas por período de 30 días (4 × por semana), también las libres incluidas (4).
  v_pi := periodo_inicio(c.proximo_pago, p_fecha);
  if t.del_plan and c.acumula is null and (select count(*) from turnos where cliente_id = t.cliente_id and id <> t.id and del_plan
      and estado <> 'cancelado' and fecha >= v_pi and fecha < v_pi + 30) >= 4 * v_max then
    raise exception 'Ya hay % sesiones en ese mes (del % al %)', 4 * v_max, to_char(v_pi, 'DD/MM'), to_char(v_pi + 29, 'DD/MM');
  end if;
  if t.oferta_id ~ '^extra-[0-9]+$' and (select count(*) from turnos where cliente_id = t.cliente_id and id <> t.id
      and oferta_id = t.oferta_id and estado <> 'cancelado' and fecha >= v_pi and fecha < v_pi + 30) >= 4 then
    raise exception 'Esa sesión libre ya se usó 4 veces en ese mes';
  end if;
  if t.del_plan and exists (select 1 from turnos where cliente_id = t.cliente_id and id <> t.id and del_plan
      and estado <> 'cancelado' and fecha = p_fecha) then
    raise exception 'Ya hay una sesión del protocolo ese día';
  end if;
  if t.del_plan and c.acumula is null and bloques_protocolo(t.cliente_id, t.oferta_id) >= v_max and exists (select 1 from turnos where cliente_id = t.cliente_id and id <> t.id and del_plan
      and estado <> 'cancelado' and oferta_id = t.oferta_id and semana(fecha) = semana(p_fecha)) then
    raise exception 'Ese día del protocolo ya está reservado esa semana';
  end if;
  perform trabar_dia(least(p_fecha, t.fecha));
  perform trabar_dia(greatest(p_fecha, t.fecha));
  v_tramos := armar_tramos(t.pasos, p_inicio);
  if exists (select 1 from turnos where cliente_id = t.cliente_id and id <> t.id and fecha = p_fecha and estado <> 'cancelado'
             and inicio < (v_tramos->-1->>'end')::int and fin > p_inicio) then
    raise exception 'Ya hay otra sesión suya en ese horario';
  end if;
  v_motivo := chequear(p_fecha, v_tramos, t.id);
  if v_motivo is not null then raise exception 'No entra en ese horario (%)', v_motivo; end if;
  update turnos set fecha = p_fecha, inicio = p_inicio, fin = (v_tramos->-1->>'end')::int, tramos = v_tramos
    where id = p_id returning * into t;
  if not es_dueno() and t.cliente_id is distinct from mi_cliente_id() then t.motivo := null; end if;
  return t;
end $$;
