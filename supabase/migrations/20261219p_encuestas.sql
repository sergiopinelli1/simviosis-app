-- Sergio 19/12: encuesta opcional después de cada sesión (beneficios percibidos). El cliente responde
-- las suyas; el host las ve todas para "Mayores beneficios percibidos" en Números.
create table if not exists public.encuestas (
  id uuid primary key default gen_random_uuid(),
  turno_id uuid not null unique references public.turnos(id) on delete cascade,
  cliente_id uuid references public.clientes(id) on delete cascade,
  beneficios text[] not null default '{}' check (beneficios <@ array['energia', 'fatiga', 'relajado', 'claridad', 'dolor', 'sueno', 'rendimiento', 'nada']::text[]),
  created_at timestamptz not null default now()
);
alter table public.encuestas enable row level security;
drop policy if exists "ver encuestas" on public.encuestas;
create policy "ver encuestas" on public.encuestas for select using (cliente_id = mi_cliente_id() or es_host());
drop policy if exists "cliente responde encuesta" on public.encuestas;
create policy "cliente responde encuesta" on public.encuestas for insert with check (
  cliente_id = mi_cliente_id() and exists (select 1 from turnos t where t.id = turno_id and t.cliente_id = mi_cliente_id() and t.estado <> 'cancelado'));
drop policy if exists "cliente cambia encuesta" on public.encuestas;
create policy "cliente cambia encuesta" on public.encuestas for update using (cliente_id = mi_cliente_id()) with check (cliente_id = mi_cliente_id());
drop policy if exists "host borra encuestas" on public.encuestas;
create policy "host borra encuestas" on public.encuestas for delete using (es_host());
