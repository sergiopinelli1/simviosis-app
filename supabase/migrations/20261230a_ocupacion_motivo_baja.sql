-- Sergio 30/12: al registrarse, a qué se dedica; y al darse de baja, por qué se va (botones y, si quiere, texto).

-- Solo para quien se registra de acá en más (Sergio 30/12): a los clientes que ya estaban no se les pregunta ni se les carga nada nuevo.
-- acepto_version = versión de la política que aceptó al registrarse. Vacía = cliente de antes.

-- ---------- A qué se dedica ----------
alter table public.clientes add column if not exists acepto_version text check (char_length(acepto_version) <= 20);
alter table public.clientes add column if not exists ocupacion text check (ocupacion in ('empleado', 'emprendedor', 'empresario', 'profesional',
  'comerciante', 'oficio', 'deportista', 'entrenador', 'salud', 'docente', 'creador', 'estudiante', 'hogar', 'jubilado', 'sin_trabajo', 'otro'));
alter table public.clientes add column if not exists ocupacion_otro text check (char_length(ocupacion_otro) <= 120);

drop function if exists public.guardar_mis_datos(text, date, text, text[], boolean, text, text, text, boolean, text);
create or replace function public.guardar_mis_datos(p_nombre text, p_nacimiento date, p_celular text,
  p_objetivos text[] default null, p_acepta boolean default null, p_conocio text default null, p_conocio_otro text default null,
  p_sexo text default null, p_promos boolean default null, p_entrena text default null,
  p_ocupacion text default null, p_ocupacion_otro text default null, p_version text default null)
returns public.clientes
language plpgsql security definer set search_path = public as $$
declare c clientes; v_nuevo boolean;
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
  select acepto_version is not null or (acepto_terminos_at is null and p_acepta and p_version is not null) into v_nuevo from clientes where user_id = auth.uid();
  update clientes set nombre = trim(p_nombre), fecha_nacimiento = p_nacimiento,
    edad = extract(year from age(current_date, p_nacimiento))::int,
    celular = trim(p_celular), objetivos = p_objetivos, como_nos_conocio = p_conocio,
    sexo = coalesce(p_sexo, sexo), entrena = coalesce(p_entrena, entrena),
    ocupacion = case when v_nuevo then coalesce(p_ocupacion, ocupacion) end,
    ocupacion_otro = case when v_nuevo and p_ocupacion = 'otro' then nullif(left(trim(p_ocupacion_otro), 120), '') end,
    acepto_version = case when v_nuevo then coalesce(acepto_version, p_version) end,
    acepta_promos = coalesce(p_promos, acepta_promos),
    como_nos_conocio_otro = case when p_conocio = 'otro' then left(trim(p_conocio_otro), 120) end,
    acepto_terminos_at = case when p_acepta then coalesce(acepto_terminos_at, now()) else acepto_terminos_at end
  where user_id = auth.uid() returning * into c;
  if c.id is null then raise exception 'No encontramos tu ficha'; end if;
  return c;
end $$;
revoke execute on function public.guardar_mis_datos(text, date, text, text[], boolean, text, text, text, boolean, text, text, text, text) from public, anon;
grant execute on function public.guardar_mis_datos(text, date, text, text[], boolean, text, text, text, boolean, text, text, text, text) to authenticated;

-- ---------- Por qué se va ----------
-- Una fila por baja y por quién contestó: 'host' (lo cargó el dueño), 'cliente' (lo contó en la app) o 'cuenta' (borró su cuenta: queda sin nombre).
-- desde = día en que dejó de ser socio: el de la baja, o el del vencimiento si venció antes.
create table if not exists public.bajas (
  id uuid primary key default gen_random_uuid(),
  cliente_id uuid references public.clientes(id) on delete cascade,
  desde date not null,
  motivo text not null check (motivo in ('precio', 'tiempo', 'resultados', 'distancia', 'horarios', 'salud', 'pausa', 'objetivo', 'atencion', 'otro_lugar', 'no_uso', 'otro')),
  detalle text check (char_length(detalle) <= 500),
  origen text not null check (origen in ('host', 'cliente', 'cuenta')),
  socio boolean not null default false,
  created_at timestamptz not null default now(),
  check ((origen = 'cuenta') = (cliente_id is null)),
  unique (cliente_id, desde, origen)
);
alter table public.bajas enable row level security;
-- El cliente ve solo lo que contestó él, no lo que anotó el dueño. Se escribe únicamente con las funciones de abajo.
drop policy if exists "ver bajas" on public.bajas;
create policy "ver bajas" on public.bajas for select using (es_dueno() or (origen = 'cliente' and cliente_id = mi_cliente_id()));

create or replace function public.contar_baja(p_motivo text, p_detalle text default null, p_cliente uuid default null) returns void
language plpgsql security definer set search_path = public as $$
declare c clientes; v_desde date;
begin
  if p_cliente is not null and not es_dueno() then raise exception 'Solo para hosts'; end if;
  select * into c from clientes where id = coalesce(p_cliente, mi_cliente_id());
  if c.id is null then raise exception 'No encontramos la ficha'; end if;
  if c.acepto_version is null then raise exception 'Es un cliente de antes: el motivo no se guarda'; end if;
  v_desde := case when c.estado = 'baja' then least((c.baja_at at time zone 'America/Argentina/Buenos_Aires')::date, case when c.protocolo is not null then c.proximo_pago end)
    when c.estado = 'activo' and c.protocolo is not null and c.proximo_pago < ahora_ar()::date then c.proximo_pago end;
  if v_desde is null then raise exception 'Tu membresía sigue activa'; end if;
  insert into bajas (cliente_id, desde, motivo, detalle, origen, socio)
    values (c.id, v_desde, p_motivo, nullif(left(trim(p_detalle), 500), ''), case when p_cliente is null then 'cliente' else 'host' end, c.protocolo is not null)
    on conflict (cliente_id, desde, origen) do update set motivo = excluded.motivo, detalle = excluded.detalle, created_at = now();
end $$;

-- Borrar la cuenta contando el motivo: se guarda la respuesta sin ningún dato que diga de quién es.
create or replace function public.cerrar_mi_cuenta(p_motivo text default null, p_detalle text default null) returns void
language plpgsql security definer set search_path = public as $$
declare c clientes;
begin
  select * into c from clientes where id = mi_cliente_id();
  if c.acepto_version is not null and p_motivo is not null then
    insert into bajas (desde, motivo, detalle, origen, socio)
      values (ahora_ar()::date, p_motivo, nullif(left(trim(p_detalle), 500), ''), 'cuenta', c.protocolo is not null and c.estado in ('activo', 'baja'));
  end if;
  perform borrar_mi_cuenta();
end $$;
revoke execute on function public.contar_baja(text, text, uuid), public.cerrar_mi_cuenta(text, text) from public, anon;
grant execute on function public.contar_baja(text, text, uuid), public.cerrar_mi_cuenta(text, text) to authenticated;

-- "Quién hizo qué": que diga cuando se corrige la ocupación.
do $$
declare d text; n text;
begin
  d := pg_get_functiondef('public.registrar_actividad()'::regprocedure);
  if position('"ocupacion"' in d) = 0 then
    n := replace(d, '"entrena":"entrenamiento",', '"entrena":"entrenamiento","ocupacion":"a qué se dedica",');
    if n = d then raise exception 'No se pudo ajustar registrar_actividad'; end if;
    execute n;
  end if;
end $$;
