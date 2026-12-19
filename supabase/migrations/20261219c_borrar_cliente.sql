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
