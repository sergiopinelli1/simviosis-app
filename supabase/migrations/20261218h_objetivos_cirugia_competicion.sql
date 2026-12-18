-- Objetivos nuevos (Sergio 18/12): cirugía y competición puntual.
alter table public.clientes drop constraint if exists clientes_objetivos_check;
alter table public.clientes add constraint clientes_objetivos_check
  check (objetivos <@ array['bienestar', 'longevidad', 'estetica', 'deporte', 'dolores', 'cirugia', 'competicion']::text[]);
