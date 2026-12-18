-- Opciones de "¿Cómo nos conociste?" (Sergio 18/12): se suma "Publicación en Instagram".
alter table public.clientes drop constraint if exists clientes_como_nos_conocio_check;
alter table public.clientes add constraint clientes_como_nos_conocio_check
  check (como_nos_conocio in ('recomendacion', 'publicacion_instagram', 'instagram', 'google', 'local', 'profesional', 'anuncio_instagram', 'anuncio_facebook', 'anuncio_google', 'otro'));
