-- Host puede desactivar el aviso de reservas en su dispositivo (Sergio 18/12).
create or replace function public.borrar_push_host(p_endpoint text) returns void
language sql security definer set search_path = public as $$
  delete from push_hosts where endpoint = p_endpoint and email = public.mi_email()
$$;
revoke execute on function public.borrar_push_host(text) from public, anon;
grant execute on function public.borrar_push_host(text) to authenticated;
