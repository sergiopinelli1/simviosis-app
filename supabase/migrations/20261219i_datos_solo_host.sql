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
