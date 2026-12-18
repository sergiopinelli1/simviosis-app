-- Dar de baja clientes sin borrar la ficha (Sergio 18/12): estado 'baja' no puede reservar.
alter table public.clientes drop constraint if exists clientes_estado_check;
alter table public.clientes add constraint clientes_estado_check
  check (estado in ('nuevo', 'invitado', 'pendiente', 'activo', 'baja'));
alter table public.clientes add column if not exists baja_at timestamptz;
