-- Registro (Sergio 18/12): fecha de nacimiento (la edad se calcula sola)
-- y objetivos (bienestar, longevidad, estética, deporte, dolores/lesiones).
alter table public.clientes add column if not exists fecha_nacimiento date;
alter table public.clientes add column if not exists objetivos text[];
alter table public.clientes drop constraint if exists clientes_objetivos_check;
alter table public.clientes add constraint clientes_objetivos_check
  check (objetivos <@ array['bienestar', 'longevidad', 'estetica', 'deporte', 'dolores']::text[]);

drop function if exists public.guardar_mis_datos(text, int, text, boolean);
create or replace function public.guardar_mis_datos(p_nombre text, p_nacimiento date, p_celular text,
  p_objetivos text[] default null, p_acepta boolean default null)
returns public.clientes
language plpgsql security definer set search_path = public as $$
declare c clientes;
begin
  if coalesce(trim(p_nombre), '') = '' or p_nacimiento is null or coalesce(trim(p_celular), '') = ''
     or coalesce(cardinality(p_objetivos), 0) = 0 then
    raise exception 'Completá nombre, fecha de nacimiento, celular y objetivo';
  end if;
  if p_nacimiento > current_date or p_nacimiento < current_date - interval '110 years' then
    raise exception 'Revisá la fecha de nacimiento';
  end if;
  update clientes set nombre = trim(p_nombre), fecha_nacimiento = p_nacimiento,
    edad = extract(year from age(current_date, p_nacimiento))::int,
    celular = trim(p_celular), objetivos = p_objetivos,
    acepto_terminos_at = case when p_acepta then coalesce(acepto_terminos_at, now()) else acepto_terminos_at end
  where user_id = auth.uid() returning * into c;
  if c.id is null then raise exception 'No encontramos tu ficha'; end if;
  return c;
end $$;
revoke execute on function public.guardar_mis_datos(text, date, text, text[], boolean) from public, anon;
grant execute on function public.guardar_mis_datos(text, date, text, text[], boolean) to authenticated;
