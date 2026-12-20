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
