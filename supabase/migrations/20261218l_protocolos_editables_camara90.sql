-- 1) Cámara de 90 min como terapia suelta (Sergio 18/12).
insert into public.ofertas (id, protocolo_id, nombre, bloque, pasos, orden) values
  ('t-hiperlarga', null, 'Cámara hiperbárica 90 min', null, '[{"k":"hiper","label":"Cámara hiperbárica","res":["hiper"],"min":90}]', 7)
on conflict (id) do update set nombre = excluded.nombre, pasos = excluded.pasos;

-- 2) El host edita los protocolos estándar (días, terapias, minutos, veces por semana y libres).
create or replace function public.guardar_protocolo(p_id text, p_bloques jsonb, p_por_semana int, p_extras jsonb default '[]'::jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare v jsonb; p protocolos; pref text; base int; i int := 0; blk jsonb;
begin
  if not es_host() then raise exception 'Solo para hosts'; end if;
  select * into p from protocolos where id = p_id;
  if p.id is null then raise exception 'Protocolo inexistente'; end if;
  if p_por_semana is null or p_por_semana not between 1 and 7 then raise exception 'Veces por semana: entre 1 y 7'; end if;
  v := normalizar_bloques(p_bloques);
  if v is null then raise exception 'Falta la distribución'; end if;
  select regexp_replace(min(id), '-[0-9]+$|-s$', ''), min(orden) into pref, base from ofertas where protocolo_id = p_id;
  pref := coalesce(pref, p_id); base := coalesce(base, 100);
  update protocolos set por_semana = p_por_semana, extras = coalesce(normalizar_pasos(p_extras, 10), '[]'::jsonb) where id = p_id;
  -- Los turnos guardan sus propios pasos: reemplazar los bloques no toca lo ya reservado.
  delete from ofertas where protocolo_id = p_id;
  for blk in select * from jsonb_array_elements(v) loop
    i := i + 1;
    insert into ofertas (id, protocolo_id, nombre, bloque, pasos, orden)
    values (case when jsonb_array_length(v) = 1 and p_id like 'm-%' then pref || '-s' else pref || '-' || i end,
            p_id, p.nombre || ' · ' || (blk->>'name'), blk->>'name', blk->'steps', base + i - 1);
  end loop;
end $$;
revoke execute on function public.guardar_protocolo(text, jsonb, int, jsonb) from public, anon;
grant execute on function public.guardar_protocolo(text, jsonb, int, jsonb) to authenticated;
