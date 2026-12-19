-- Sergio 19/12: el host puede abrir horarios que normalmente están cerrados (domingos, el corte de 13 a 15).
-- Una apertura suma un tramo a ese día; los tramos que se tocan se unen (8-13 + 13-15 + 15-22 = 8-22).
create table if not exists public.aperturas (
  id uuid primary key default gen_random_uuid(),
  fecha date not null,
  inicio int not null check (inicio >= 360),
  fin int not null check (fin <= 1440 and fin > inicio),
  motivo text,
  created_at timestamptz not null default now()
);
create index if not exists aperturas_fecha on public.aperturas (fecha);
alter table public.aperturas enable row level security;
drop policy if exists "aperturas visibles" on public.aperturas;
create policy "aperturas visibles" on public.aperturas for select using (auth.uid() is not null);
drop policy if exists "host abre" on public.aperturas;
create policy "host abre" on public.aperturas for insert with check (es_host());
drop policy if exists "host cierra apertura" on public.aperturas;
create policy "host cierra apertura" on public.aperturas for delete using (es_host());

-- Horario base (L-V 8-13 y 15-22, sáb 10-20, dom cerrado) + aperturas del host ese día.
create or replace function public.franjas(d date) returns int4range[]
language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(r order by r), array[]::int4range[]) from unnest((
    select range_agg(x) from (
      select unnest(case extract(isodow from d)::int
        when 7 then array[]::int4range[]
        when 6 then array[int4range(600, 1200)]
        else array[int4range(480, 780), int4range(900, 1320)] end) x
      union all
      select int4range(inicio, fin) from aperturas where fecha = d) u)) r
$$;
