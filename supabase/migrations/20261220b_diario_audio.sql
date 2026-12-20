-- Sergio 20/12: en el diario, además de la carita, el cliente puede grabar un audio del día.
-- El audio es privado: solo lo escucha el propio cliente (carpeta <cliente_id>/ del bucket 'diario').
-- transcripcion queda lista para cuando se conecte la IA que saca conclusiones.
alter table public.diario add column if not exists audio text;
alter table public.diario add column if not exists transcripcion text;

-- Bucket privado para los audios (no va en schema.sql: las pruebas locales no tienen storage).
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('diario', 'diario', false, 10485760, array['audio/webm', 'audio/mp4', 'audio/ogg', 'audio/mpeg', 'audio/aac', 'audio/x-m4a', 'audio/wav'])
on conflict (id) do nothing;
drop policy if exists "audios propios ver" on storage.objects;
drop policy if exists "audios propios subir" on storage.objects;
drop policy if exists "audios propios borrar" on storage.objects;
create policy "audios propios ver" on storage.objects for select to authenticated
  using (bucket_id = 'diario' and (storage.foldername(name))[1] = public.mi_cliente_id()::text);
create policy "audios propios subir" on storage.objects for insert to authenticated
  with check (bucket_id = 'diario' and (storage.foldername(name))[1] = public.mi_cliente_id()::text);
create policy "audios propios borrar" on storage.objects for delete to authenticated
  using (bucket_id = 'diario' and (storage.foldername(name))[1] = public.mi_cliente_id()::text);
