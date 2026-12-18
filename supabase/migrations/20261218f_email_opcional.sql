-- Clientes cargados por el host sin cuenta ni app: el mail pasa a ser opcional.
alter table public.clientes alter column email drop not null;
