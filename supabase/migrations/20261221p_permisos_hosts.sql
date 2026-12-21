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

-- Control final: si el dueño perdiera su acceso, se deshace todo.
do $$ begin
  perform set_config('request.jwt.claims', json_build_object('email', (select email from public.hosts where dueno limit 1))::text, true);
  if not (public.es_dueno() and public.es_editor() and public.es_host()) then raise exception 'El dueño perdería su acceso'; end if;
  perform set_config('request.jwt.claims', '', true);
end $$;
