-- Fecha de inicio de la membresía (Sergio 17/12): se pone sola al aprobar/dar
-- el alta y el host la puede cambiar; al cambiarla, el vencimiento pasa a un mes después.
alter table public.clientes add column if not exists inicio_membresia date;
update public.clientes
  set inicio_membresia = least(created_at::date, (proximo_pago - interval '1 month')::date)
  where inicio_membresia is null and protocolo is not null and proximo_pago is not null;
