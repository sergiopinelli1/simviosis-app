-- Sergio 19/12: consentimiento escaneado (foto o PDF) guardado en la ficha de cada cliente.
-- Bucket privado: solo los hosts suben, ven y eliminan. Ruta: <cliente_id>/<archivo>.
-- (No va en schema.sql: las pruebas locales no tienen el esquema storage.)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('consentimientos', 'consentimientos', false, 15728640,
        array['application/pdf', 'image/jpeg', 'image/png', 'image/heic', 'image/heif', 'image/webp'])
on conflict (id) do nothing;
drop policy if exists "hosts ven consentimientos" on storage.objects;
drop policy if exists "hosts suben consentimientos" on storage.objects;
drop policy if exists "hosts borran consentimientos" on storage.objects;
create policy "hosts ven consentimientos" on storage.objects for select to authenticated using (bucket_id = 'consentimientos' and public.es_host());
create policy "hosts suben consentimientos" on storage.objects for insert to authenticated with check (bucket_id = 'consentimientos' and public.es_host());
create policy "hosts borran consentimientos" on storage.objects for delete to authenticated using (bucket_id = 'consentimientos' and public.es_host());
