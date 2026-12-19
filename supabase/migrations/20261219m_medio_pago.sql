-- Sergio 19/12: por dónde fue cada cobro.
alter table public.pagos add column if not exists medio text check (medio in ('transferencia', 'mercadopago', 'debito', 'credito', 'efectivo'));
