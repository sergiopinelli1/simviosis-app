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

-- Todos los días 00:00 UTC = 21:00 en Argentina (no va en schema.sql: las pruebas no tienen pg_cron).
select cron.unschedule(jobid) from cron.job where jobname = 'diario';
select cron.schedule('diario', '0 0 * * *', $$
  select net.http_post(
    url := 'https://rzkxnjzuyiuunkgodhln.supabase.co/functions/v1/recordatorios',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron-key', public.recordatorios_clave()),
    body := '{"tipo":"diario"}'::jsonb,
    timeout_milliseconds := 60000)
$$);
