-- Precios y cobros: solo los ve el host (Sergio 18/12). Los clientes no ven precios.
create table if not exists public.precios (
  id text primary key,            -- id del protocolo/membresía (longevidad, m-sauna-3) o de la oferta suelta (t-hiper, pd-cam)
  monto integer check (monto >= 0),
  promo integer check (promo >= 0), -- precio del primer mes, si hay promoción
  actualizado_at timestamptz not null default now()
);
create table if not exists public.pagos (
  id uuid primary key default gen_random_uuid(),
  cliente_id uuid references public.clientes(id) on delete set null, -- si el cliente borra su cuenta, el cobro queda para los números
  fecha date not null default (now() at time zone 'America/Argentina/Buenos_Aires')::date,
  protocolo text,
  monto integer not null check (monto >= 0),
  created_at timestamptz not null default now()
);
create index if not exists pagos_fecha on public.pagos (fecha);
alter table public.precios enable row level security;
alter table public.pagos enable row level security;
create policy "host ve precios" on public.precios for select using (es_host());
create policy "host carga precios" on public.precios for insert with check (es_host());
create policy "host cambia precios" on public.precios for update using (es_host()) with check (es_host());
create policy "host borra precios" on public.precios for delete using (es_host());
create policy "host ve pagos" on public.pagos for select using (es_host());
create policy "host registra pagos" on public.pagos for insert with check (es_host());
create policy "host corrige pagos" on public.pagos for delete using (es_host());

-- Precios de la web (dic 2026). monto = precio normal; promo = primer mes.
insert into public.precios (id, monto, promo) values
  ('bienestar', 320000, 290000), ('longevidad', 540000, 500000), ('deporte', 290000, 270000), ('deporte-base', 140000, 110000),
  ('estetica', 160000, null), ('restored', 250000, null), ('tissue', 720000, null),
  ('m-hiper-1', 220000, null), ('m-hiper-2', 400000, null), ('m-hiper-3', 540000, null),
  ('m-luz-3', 110000, 90000), ('m-luz-5', 140000, 120000), ('m-crio-3', 110000, 90000), ('m-crio-5', 140000, 120000),
  ('m-botas-3', 110000, 90000), ('m-botas-5', 140000, 120000), ('m-sauna-3', 110000, 90000), ('m-sauna-5', 140000, null),
  ('m-contraste-3', 140000, 110000), ('m-contraste-5', null, null),
  ('t-hiper', 85000, null), ('t-hiperlarga', 100000, null), ('t-luz', 40000, null), ('t-sauna', 40000, null), ('t-botas', 40000, null),
  ('t-crio', 40000, null), ('t-contraste', 40000, null), ('pd-cam', null, null), ('pd-cam-c', null, null), ('pd', null, null), ('pd-c', null, null)
on conflict (id) do nothing;
