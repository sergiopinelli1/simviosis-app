-- 1) "Protocolo base" (Sergio 17/12): es la base de todos los protocolos,
--    los demás son la base + sesiones de cámara. Va primero en la lista.
update public.protocolos set nombre = 'Protocolo base', nombre_largo = 'Protocolo base', orden = 0 where id = 'deporte-base';
update public.ofertas set nombre = replace(nombre, 'Rendimiento deportivo base', 'Protocolo base') where protocolo_id = 'deporte-base';
update public.turnos set nombre = replace(nombre, 'Rendimiento deportivo base', 'Protocolo base') where nombre like 'Rendimiento deportivo base%';

-- 2) Recordatorio del turno de mañana como notificación de la app en el celular
--    (Web Push). Todos los días a las 18:00 de Argentina pg_cron llama a la
--    función `recordatorios`, que avisa a cada cliente con turno al día siguiente.
create extension if not exists pg_cron;
create extension if not exists pg_net;

-- Celulares que activaron los avisos (uno por navegador/app instalada).
create table if not exists public.push_suscripciones (
  endpoint text primary key,
  cliente_id uuid not null references public.clientes(id) on delete cascade,
  p256dh text not null,
  auth text not null,
  created_at timestamptz not null default now()
);
create index if not exists push_suscripciones_cliente on public.push_suscripciones (cliente_id);
alter table public.push_suscripciones enable row level security;
drop policy if exists push_propias on public.push_suscripciones;
create policy push_propias on public.push_suscripciones
  for select using (cliente_id = public.mi_cliente_id());

create or replace function public.guardar_push(p_endpoint text, p_p256dh text, p_auth text) returns void
language plpgsql security definer set search_path = public as $$
declare v uuid := public.mi_cliente_id();
begin
  if v is null then raise exception 'Sin cliente'; end if;
  insert into push_suscripciones (endpoint, cliente_id, p256dh, auth) values (p_endpoint, v, p_p256dh, p_auth)
  on conflict (endpoint) do update set cliente_id = v, p256dh = excluded.p256dh, auth = excluded.auth;
end $$;

create or replace function public.borrar_push(p_endpoint text) returns void
language sql security definer set search_path = public as $$
  delete from push_suscripciones where endpoint = p_endpoint and cliente_id = public.mi_cliente_id()
$$;

-- Claves VAPID: las genera la función la primera vez. La privada no sale de acá.
create table if not exists public.push_config (
  id int primary key default 1 check (id = 1),
  public_key text not null,
  private_key text not null
);
alter table public.push_config enable row level security;

create or replace function public.push_clave_publica() returns text
language sql stable security definer set search_path = public as $$
  select public_key from push_config where id = 1
$$;

-- Registro de avisos mandados: uno por turno (si se mueve de día u hora, va otro).
create table if not exists public.recordatorios (
  id uuid primary key default gen_random_uuid(),
  turno_id uuid not null references public.turnos(id) on delete cascade,
  fecha date not null,
  inicio int not null,
  ok boolean not null,
  detalle text,
  created_at timestamptz not null default now()
);
create unique index if not exists recordatorios_unico on public.recordatorios (turno_id, fecha, inicio) where ok;
alter table public.recordatorios enable row level security;
drop policy if exists recordatorios_host on public.recordatorios;
create policy recordatorios_host on public.recordatorios for select using (public.es_host());

-- Clave con la que el cron llama a la función (en Vault).
do $$ begin
  if not exists (select 1 from vault.secrets where name = 'recordatorios_cron') then
    perform vault.create_secret(encode(extensions.gen_random_bytes(24), 'hex'), 'recordatorios_cron');
  end if;
end $$;

create or replace function public.recordatorios_clave() returns text
language sql security definer set search_path = '' as $$
  select decrypted_secret from vault.decrypted_secrets where name = 'recordatorios_cron'
$$;
revoke all on function public.recordatorios_clave() from public, anon, authenticated;
grant execute on function public.recordatorios_clave() to service_role;

-- Todos los días 21:00 UTC = 18:00 en Argentina.
select cron.unschedule(jobid) from cron.job where jobname = 'recordatorios';
select cron.schedule('recordatorios', '0 21 * * *', $$
  select net.http_post(
    url := 'https://rzkxnjzuyiuunkgodhln.supabase.co/functions/v1/recordatorios',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron-key', public.recordatorios_clave()),
    body := '{}'::jsonb,
    timeout_milliseconds := 60000)
$$);
