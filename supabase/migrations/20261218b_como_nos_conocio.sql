-- "¿Cómo nos conociste?" (Sergio 18/12), una opción obligatoria al completar los datos.
alter table public.clientes add column if not exists como_nos_conocio text
  check (como_nos_conocio in ('recomendacion', 'google', 'local', 'profesional', 'anuncio_instagram', 'anuncio_facebook', 'anuncio_google', 'instagram', 'otro'));

drop function if exists public.guardar_mis_datos(text, date, text, text[], boolean);
create or replace function public.guardar_mis_datos(p_nombre text, p_nacimiento date, p_celular text,
  p_objetivos text[] default null, p_acepta boolean default null, p_conocio text default null)
returns public.clientes
language plpgsql security definer set search_path = public as $$
declare c clientes;
begin
  if coalesce(trim(p_nombre), '') = '' or p_nacimiento is null or coalesce(trim(p_celular), '') = ''
     or coalesce(cardinality(p_objetivos), 0) = 0 or coalesce(p_conocio, '') = '' then
    raise exception 'Completá nombre, fecha de nacimiento, celular, objetivo y cómo nos conociste';
  end if;
  if p_nacimiento > current_date or p_nacimiento < current_date - interval '110 years' then
    raise exception 'Revisá la fecha de nacimiento';
  end if;
  update clientes set nombre = trim(p_nombre), fecha_nacimiento = p_nacimiento,
    edad = extract(year from age(current_date, p_nacimiento))::int,
    celular = trim(p_celular), objetivos = p_objetivos, como_nos_conocio = p_conocio,
    acepto_terminos_at = case when p_acepta then coalesce(acepto_terminos_at, now()) else acepto_terminos_at end
  where user_id = auth.uid() returning * into c;
  if c.id is null then raise exception 'No encontramos tu ficha'; end if;
  return c;
end $$;
revoke execute on function public.guardar_mis_datos(text, date, text, text[], boolean, text) from public, anon;
grant execute on function public.guardar_mis_datos(text, date, text, text[], boolean, text) to authenticated;
