-- Sergio 20/12: diario estilo Daylio. Cada cliente anota cómo se sintió cada día (ánimo 1 a 5, actividades y una nota).
-- Es privado: solo lo ve el propio cliente. El host ve únicamente totales, con resumen_diario().
create table if not exists public.diario (
  id uuid primary key default gen_random_uuid(),
  cliente_id uuid not null references public.clientes(id) on delete cascade,
  fecha date not null,
  animo int not null check (animo between 1 and 5),
  actividades text[] not null default '{}' check (actividades <@ array['entrene', 'dormi', 'sano', 'trabajo', 'estres', 'medite', 'social', 'naturaleza', 'alcohol', 'pantallas', 'dolor', 'descanso']::text[]),
  nota text check (char_length(nota) <= 500),
  created_at timestamptz not null default now(),
  unique (cliente_id, fecha)
);
alter table public.diario enable row level security;
drop policy if exists "diario propio" on public.diario;
create policy "diario propio" on public.diario for all using (cliente_id = mi_cliente_id()) with check (cliente_id = mi_cliente_id() and fecha <= ahora_ar()::date);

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
    'por_animo', (select coalesce(jsonb_object_agg(animo, n), '{}'::jsonb) from (select animo, count(*) n from d group by animo) x),
    'actividades', (select coalesce(jsonb_object_agg(a, jsonb_build_object('n', n, 'animo', prom)), '{}'::jsonb)
                    from (select a, count(*) n, round(avg(animo), 2) prom from d, unnest(actividades) a group by a) y)
  ) into r;
  return r;
end $$;
revoke execute on function public.resumen_diario(date) from public, anon;
grant execute on function public.resumen_diario(date) to authenticated;
